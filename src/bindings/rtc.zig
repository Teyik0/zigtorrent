const std = @import("std");
const rtc_swarm = @import("../session/rtc_swarm.zig");
const errors = @import("errors.zig");
const turn_wire = @import("../net/turn/wire.zig");

pub const header_bytes = 40;
pub const operation_configure = 83;
pub const operation_snapshot = 84;
pub const operation_first = operation_configure;
pub const operation_last = operation_snapshot;
pub const address_bytes_max = 64;
pub const turn_server_bytes_max = rtc_swarm.rtc_turn.url_bytes_max +
    turn_wire.username_bytes_max + turn_wire.password_bytes_max + 3;
pub const turn_bytes_max = rtc_swarm.turn_servers_max * turn_server_bytes_max;
pub const request_bytes_max = header_bytes + 2 * address_bytes_max +
    rtc_swarm.trackers_max * (rtc_swarm.url_bytes_max + 1) + turn_bytes_max;
pub const snapshot_bytes = 88;

pub const Request = struct {
    operation: u32,
    session: u32,
    urls: [rtc_swarm.trackers_max][]const u8 = undefined,
    urls_len: u8 = 0,
    bind_address: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) },
    stun_server: ?std.Io.net.IpAddress = null,
    turn: [rtc_swarm.turn_servers_max]rtc_swarm.TurnServer = undefined,
    turn_len: u8 = 0,

    pub fn config(self: *const Request) rtc_swarm.Config {
        return .{
            .trackers = self.urls[0..self.urls_len],
            .bind_address = self.bind_address,
            .stun_server = self.stun_server,
            .turn_servers = self.turn[0..self.turn_len],
        };
    }
};

pub fn decode(bytes: []const u8) !Request {
    if (bytes.len < header_bytes or bytes.len > request_bytes_max or
        !std.mem.eql(u8, bytes[0..4], "ZTE1")) return error.InvalidEngineRequest;
    const operation = read_u32(bytes, 4);
    if (operation < operation_first or operation > operation_last)
        return error.InvalidEngineOperation;
    if (read_u32(bytes, 8) != 0) return error.InvalidEngineRequest;
    var result: Request = .{ .operation = operation, .session = read_u32(bytes, 36) };
    const count = read_u32(bytes, 12);
    const bind_len = read_u32(bytes, 16);
    const stun_len = read_u32(bytes, 20);
    const urls_len = read_u32(bytes, 24);
    const turn_count = read_u32(bytes, 28);
    const turn_len = read_u32(bytes, 32);
    const payload = bytes[header_bytes..];
    if (@as(u64, bind_len) + stun_len + urls_len + turn_len != payload.len)
        return error.InvalidEngineRequest;
    if (operation == operation_snapshot) {
        if (payload.len != 0 or count != 0 or turn_count != 0)
            return error.InvalidEngineRequest;
        return result;
    }
    if (count > rtc_swarm.trackers_max) return error.RtcTrackersFull;
    if (bind_len == 0 or bind_len > address_bytes_max or stun_len > address_bytes_max)
        return error.InvalidEngineText;
    result.bind_address = try parse_address(payload[0..bind_len]);
    if (stun_len != 0) result.stun_server = try parse_address(payload[bind_len..][0..stun_len]);
    const urls_end = bind_len + stun_len + urls_len;
    try split_urls(payload[bind_len + stun_len .. urls_end], count, &result);
    try split_turn(payload[urls_end..], turn_count, &result);
    return result;
}

fn split_turn(source: []const u8, count: u32, result: *Request) !void {
    if ((count == 0) != (source.len == 0)) return error.InvalidEngineRequest;
    if (count > rtc_swarm.turn_servers_max) return error.TurnServersFull;
    if (count == 0) return;
    var fields: [3 * rtc_swarm.turn_servers_max][]const u8 = undefined;
    var fields_len: usize = 0;
    var iterator = std.mem.splitScalar(u8, source, '\n');
    while (iterator.next()) |field| {
        if (fields_len == 3 * count) return error.InvalidEngineRequest;
        fields[fields_len] = field;
        fields_len += 1;
    }
    if (fields_len != 3 * count) return error.InvalidEngineRequest;
    for (0..count) |index| {
        const url = fields[index * 3];
        if (url.len == 0 or url.len > rtc_swarm.rtc_turn.url_bytes_max)
            return error.InvalidTurnUrl;
        result.turn[index] = .{
            .url = url,
            .username = fields[index * 3 + 1],
            .credential = fields[index * 3 + 2],
        };
    }
    result.turn_len = @intCast(count);
}

fn parse_address(text: []const u8) !std.Io.net.IpAddress {
    return std.Io.net.IpAddress.parseLiteral(text) catch error.InvalidListenAddress;
}

fn split_urls(source: []const u8, count: u32, result: *Request) !void {
    if ((count == 0) != (source.len == 0)) return error.InvalidEngineRequest;
    if (count == 0) return;
    var iterator = std.mem.splitScalar(u8, source, '\n');
    while (iterator.next()) |url| {
        if (result.urls_len == count) return error.InvalidEngineRequest;
        if (url.len == 0 or url.len > rtc_swarm.url_bytes_max) return error.InvalidTrackerUrl;
        result.urls[result.urls_len] = url;
        result.urls_len += 1;
    }
    if (result.urls_len != count) return error.InvalidEngineRequest;
}

pub fn encode(output: []u8, session: u32, status: rtc_swarm.Snapshot) []const u8 {
    std.debug.assert(output.len >= snapshot_bytes);
    const bytes = output[0..snapshot_bytes];
    @memset(bytes, 0);
    @memcpy(bytes[0..4], "ZTRT");
    write_u32(bytes, 4, session);
    write_u32(bytes, 8, status.trackers);
    write_u32(bytes, 12, status.active_slots);
    write_u32(bytes, 16, failure_code(status.last_failure));
    write_u32(bytes, 80, status.turn_servers);
    const counters = [_]u64{
        status.sessions_started, status.sessions_connected, status.sessions_failed,
        status.bytes_inbound,    status.bytes_outbound,     status.sessions_relayed,
        status.relay_failures,
    };
    for (counters, 0..) |value, index|
        std.mem.writeInt(u64, bytes[24 + index * 8 ..][0..8], value, .little);
    return bytes;
}

fn failure_code(failure: ?anyerror) u32 {
    const value = failure orelse return 0;
    return @backingInt(errors.from_name(@errorName(value))) + 1;
}

fn read_u32(bytes: []const u8, offset: usize) u32 {
    return std.mem.readInt(u32, bytes[offset..][0..4], .little);
}

fn write_u32(bytes: []u8, offset: usize, value: u32) void {
    std.mem.writeInt(u32, bytes[offset..][0..4], value, .little);
}

fn test_request(output: []u8, operation: u32, fields: [4]u32, payload: []const u8) []u8 {
    @memset(output[0..header_bytes], 0);
    @memcpy(output[0..4], "ZTE1");
    write_u32(output, 4, operation);
    for (fields, 0..) |value, index| write_u32(output, 12 + index * 4, value);
    write_u32(output, 36, 7);
    @memcpy(output[header_bytes..][0..payload.len], payload);
    return output[0 .. header_bytes + payload.len];
}

test "native ABI RTC: configuration frames split tracker URLs and reject hostile lengths" {
    var buffer: [request_bytes_max]u8 = undefined;
    const payload = "127.0.0.1:0127.0.0.1:3478ws://127.0.0.1:1/a\nws://127.0.0.1:2/b";
    const frame = test_request(&buffer, operation_configure, .{ 2, 11, 14, 37 }, payload);
    const request = try decode(frame);
    const config = request.config();
    try std.testing.expectEqual(@as(usize, 2), config.trackers.len);
    try std.testing.expectEqualStrings("ws://127.0.0.1:2/b", config.trackers[1]);
    try std.testing.expectEqual(@as(u16, 3478), config.stun_server.?.getPort());
    for (0..frame.len) |length|
        try std.testing.expect(std.meta.isError(decode(frame[0..length])));
    write_u32(frame, 12, 3);
    try std.testing.expectError(error.InvalidEngineRequest, decode(frame));
    write_u32(frame, 12, 5);
    try std.testing.expectError(error.RtcTrackersFull, decode(frame));
    const cleared = test_request(&buffer, operation_configure, .{ 0, 11, 0, 0 }, "127.0.0.1:0");
    try std.testing.expectEqual(@as(usize, 0), (try decode(cleared)).config().trackers.len);
    const bad = test_request(&buffer, operation_configure, .{ 0, 3, 0, 0 }, "bad");
    try std.testing.expectError(error.InvalidListenAddress, decode(bad));
    const status = test_request(&buffer, operation_snapshot, .{ 0, 0, 0, 0 }, "");
    try std.testing.expectEqual(@as(u32, operation_snapshot), (try decode(status)).operation);
    write_u32(status, 8, 1);
    try std.testing.expectError(error.InvalidEngineRequest, decode(status));
    var output: [snapshot_bytes]u8 = undefined;
    const encoded = encode(&output, 7, .{ .trackers = 1, .bytes_inbound = 9 });
    try std.testing.expectEqualStrings("ZTRT", encoded[0..4]);
    try std.testing.expectEqual(@as(u64, 9), std.mem.readInt(u64, encoded[48..56], .little));
}

test "native ABI RTC: TURN servers decode as url username credential triples" {
    var buffer: [request_bytes_max]u8 = undefined;
    const turn = "turn:127.0.0.1:3478\nuser\nsecret\nturn:[::1]\nu2\nc2";
    const payload = "127.0.0.1:0ws://127.0.0.1:1/a" ++ turn;
    const frame = test_request(&buffer, operation_configure, .{ 1, 11, 0, 18 }, payload);
    write_u32(frame, 28, 2);
    write_u32(frame, 32, turn.len);
    const config = (try decode(frame)).config();
    try std.testing.expectEqual(@as(usize, 2), config.turn_servers.len);
    try std.testing.expectEqualStrings("secret", config.turn_servers[0].credential);
    try std.testing.expectEqualStrings("turn:[::1]", config.turn_servers[1].url);
    write_u32(frame, 28, 1);
    try std.testing.expectError(error.InvalidEngineRequest, decode(frame));
    write_u32(frame, 28, 3);
    try std.testing.expectError(error.TurnServersFull, decode(frame));
    write_u32(frame, 28, 0);
    try std.testing.expectError(error.InvalidEngineRequest, decode(frame));
    var output: [snapshot_bytes]u8 = undefined;
    const encoded = encode(&output, 7, .{
        .turn_servers = 2,
        .sessions_relayed = 3,
        .relay_failures = 4,
    });
    try std.testing.expectEqual(@as(u64, 3), std.mem.readInt(u64, encoded[64..72], .little));
    try std.testing.expectEqual(@as(u64, 4), std.mem.readInt(u64, encoded[72..80], .little));
    try std.testing.expectEqual(@as(u32, 2), std.mem.readInt(u32, encoded[80..84], .little));
}
