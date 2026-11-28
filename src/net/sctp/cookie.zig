const std = @import("std");
const Hmac = std.crypto.auth.hmac.sha2.HmacSha256;

pub const encoded_bytes = 112;
pub const Authentication = struct { key: [32]u8, binding: [32]u8 };
pub const State = struct {
    issued_ms: u64,
    lifetime_ms: u32,
    local_tag: u32,
    remote_tag: u32,
    local_tsn: u32,
    remote_tsn: u32,
    local_window_bytes: u32,
    remote_window_bytes: u32,
    outbound_streams: u16,
    inbound_streams: u16,
    local_port: u16,
    remote_port: u16,
    reconfiguration: bool = false,
};

pub fn seal(value: State, authentication: Authentication, output: []u8) ![]const u8 {
    if (output.len < encoded_bytes) return error.BufferTooSmall;
    try validate(value);
    @memcpy(output[0..4], "ZTS1");
    std.mem.writeInt(u64, output[4..12], value.issued_ms, .big);
    std.mem.writeInt(u32, output[12..16], value.lifetime_ms, .big);
    std.mem.writeInt(u32, output[16..20], value.local_tag, .big);
    std.mem.writeInt(u32, output[20..24], value.remote_tag, .big);
    std.mem.writeInt(u32, output[24..28], value.local_tsn, .big);
    std.mem.writeInt(u32, output[28..32], value.remote_tsn, .big);
    std.mem.writeInt(u32, output[32..36], value.local_window_bytes, .big);
    std.mem.writeInt(u32, output[36..40], value.remote_window_bytes, .big);
    const outbound = value.outbound_streams | @as(u16, if (value.reconfiguration) 0x8000 else 0);
    std.mem.writeInt(u16, output[40..42], outbound, .big);
    std.mem.writeInt(u16, output[42..44], value.inbound_streams, .big);
    std.mem.writeInt(u16, output[44..46], value.local_port, .big);
    std.mem.writeInt(u16, output[46..48], value.remote_port, .big);
    @memcpy(output[48..80], &authentication.binding);
    @memcpy(output[80..112], &tag(output[0..80], authentication.key));
    return output[0..encoded_bytes];
}

pub fn authenticate(bytes: []const u8, authentication: Authentication) !State {
    if (bytes.len != encoded_bytes) return error.SctpInvalidCookie;
    const expected = tag(bytes[0..80], authentication.key);
    if (!std.crypto.timing_safe.eql([32]u8, expected, bytes[80..112].*))
        return error.SctpInvalidCookie;
    if (!std.mem.eql(u8, bytes[0..4], "ZTS1")) return error.SctpInvalidCookie;
    if (!std.crypto.timing_safe.eql([32]u8, authentication.binding, bytes[48..80].*))
        return error.SctpCookieWrongBinding;
    const result = State{
        .issued_ms = std.mem.readInt(u64, bytes[4..12], .big),
        .lifetime_ms = std.mem.readInt(u32, bytes[12..16], .big),
        .local_tag = std.mem.readInt(u32, bytes[16..20], .big),
        .remote_tag = std.mem.readInt(u32, bytes[20..24], .big),
        .local_tsn = std.mem.readInt(u32, bytes[24..28], .big),
        .remote_tsn = std.mem.readInt(u32, bytes[28..32], .big),
        .local_window_bytes = std.mem.readInt(u32, bytes[32..36], .big),
        .remote_window_bytes = std.mem.readInt(u32, bytes[36..40], .big),
        .outbound_streams = std.mem.readInt(u16, bytes[40..42], .big) & 0x7fff,
        .inbound_streams = std.mem.readInt(u16, bytes[42..44], .big),
        .local_port = std.mem.readInt(u16, bytes[44..46], .big),
        .remote_port = std.mem.readInt(u16, bytes[46..48], .big),
        .reconfiguration = bytes[40] & 0x80 != 0,
    };
    try validate(result);
    return result;
}

pub fn validate_time(value: State, now_ms: u64) !void {
    if (now_ms < value.issued_ms) return error.SctpCookieFromFuture;
    if (now_ms - value.issued_ms >= value.lifetime_ms) return error.SctpStaleCookie;
}

fn validate(value: State) !void {
    if (value.lifetime_ms == 0 or value.lifetime_ms > 60000 or
        value.local_tag == 0 or value.remote_tag == 0 or
        value.local_window_bytes < 1500 or value.remote_window_bytes < 1500 or
        value.outbound_streams == 0 or value.outbound_streams > 32 or
        value.inbound_streams == 0 or value.inbound_streams > 32 or
        value.local_port == 0 or value.remote_port == 0) return error.SctpInvalidCookie;
}

fn tag(bytes: []const u8, key: [32]u8) [32]u8 {
    var result: [32]u8 = undefined;
    var hmac = Hmac.init(&key);
    hmac.update("zigtorrent-sctp-cookie-v1");
    hmac.update(bytes);
    hmac.final(&result);
    return result;
}

const test_authentication: Authentication = .{ .key = @splat(5), .binding = @splat(6) };
const test_state: State = .{
    .issued_ms = 100,
    .lifetime_ms = 30000,
    .local_tag = 1,
    .remote_tag = 2,
    .local_tsn = 0xffffffff,
    .remote_tsn = 0,
    .local_window_bytes = 4096,
    .remote_window_bytes = 5242880,
    .outbound_streams = 16,
    .inbound_streams = 8,
    .local_port = 5000,
    .remote_port = 5001,
};

test "SCTP cookie: fixed state round trips expiry and binding without allocation" {
    var output: [encoded_bytes]u8 = undefined;
    const bytes = try seal(test_state, test_authentication, &output);
    try std.testing.expectEqualSlices(u8, @embedFile("testing/cookie-python.bin"), bytes);
    try std.testing.expectEqualDeep(test_state, try authenticate(bytes, test_authentication));
    try validate_time(test_state, 30099);
    try std.testing.expectError(error.SctpStaleCookie, validate_time(test_state, 30100));
    try std.testing.expectError(error.SctpCookieFromFuture, validate_time(test_state, 99));
    var other = test_authentication;
    other.binding[0] ^= 1;
    try std.testing.expectError(error.SctpCookieWrongBinding, authenticate(bytes, other));
}

test "SCTP cookie: all bit flips truncations wrong keys and bad fields reject" {
    var output: [encoded_bytes]u8 = undefined;
    _ = try seal(test_state, test_authentication, &output);
    for (0..encoded_bytes * 8) |bit| {
        var changed = output;
        changed[bit / 8] ^= @as(u8, 1) << @as(u3, @intCast(bit % 8));
        try std.testing.expectError(
            error.SctpInvalidCookie,
            authenticate(&changed, test_authentication),
        );
    }
    for (0..encoded_bytes) |length| {
        try std.testing.expectError(
            error.SctpInvalidCookie,
            authenticate(output[0..length], test_authentication),
        );
    }
    var other = test_authentication;
    other.key[0] ^= 1;
    try std.testing.expectError(error.SctpInvalidCookie, authenticate(&output, other));
    var invalid = test_state;
    invalid.local_tag = 0;
    try std.testing.expectError(
        error.SctpInvalidCookie,
        seal(invalid, test_authentication, &output),
    );
}

test "SCTP cookie: negotiated reset capability is authenticated in the bounded stream field" {
    var value = test_state;
    value.reconfiguration = true;
    var output: [encoded_bytes]u8 = undefined;
    const bytes = try seal(value, test_authentication, &output);
    try std.testing.expectEqualSlices(u8, @embedFile("testing/cookie-reconfig-python.bin"), bytes);
    try std.testing.expectEqualDeep(value, try authenticate(bytes, test_authentication));
    output[40] ^= 0x80;
    try std.testing.expectError(
        error.SctpInvalidCookie,
        authenticate(&output, test_authentication),
    );
    value.outbound_streams = 33;
    try std.testing.expectError(error.SctpInvalidCookie, seal(value, test_authentication, &output));
}
