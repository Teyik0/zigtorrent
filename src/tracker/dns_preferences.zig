const std = @import("std");
const dns = @import("../net/dns.zig");

pub const preferences_max = 16;
pub const text_bytes_max = 1024;
pub const records_max = 32;
pub const txt_type: u16 = 16;

pub const Protocol = enum { udp, tcp };

pub const Preference = struct { protocol: Protocol, port: u16 };

pub const Policy = union(enum) {
    unrestricted,
    deny_all,
    ordered: []const Preference,

    pub fn rank(self: Policy, protocol: Protocol, port: u16) ?usize {
        return switch (self) {
            .unrestricted => 0,
            .deny_all => null,
            .ordered => |preferences| for (preferences, 0..) |preference, index| {
                if (preference.protocol == protocol and preference.port == port) break index;
            } else null,
        };
    }
};

pub const Error = dns.Error || error{
    InvalidTrackerPolicy,
    ConflictingTrackerPolicy,
    TrackerPolicyTooLarge,
};

pub fn parse_text(text: []const u8, output: []Preference) Error!?Policy {
    var tokens = std.mem.tokenizeAny(u8, text, " \t");
    const marker = tokens.next() orelse return null;
    if (!std.ascii.eqlIgnoreCase(marker, "BITTORRENT")) return null;
    const first = tokens.next() orelse return error.InvalidTrackerPolicy;
    if (std.ascii.eqlIgnoreCase(first, "DENY")) {
        const scope = tokens.next() orelse return error.InvalidTrackerPolicy;
        if (!std.ascii.eqlIgnoreCase(scope, "ALL") or tokens.next() != null) {
            return error.InvalidTrackerPolicy;
        }
        return .deny_all;
    }
    var count: usize = 0;
    var token: ?[]const u8 = first;
    while (token) |entry| : (token = tokens.next()) {
        const preference = try parse_entry(entry);
        if (duplicate(output[0..count], preference)) continue;
        if (count == output.len or count == preferences_max) return error.TrackerPolicyTooLarge;
        output[count] = preference;
        count += 1;
    }
    return .{ .ordered = output[0..count] };
}

fn parse_entry(entry: []const u8) Error!Preference {
    const colon = std.mem.indexOfScalar(u8, entry, ':') orelse return error.InvalidTrackerPolicy;
    const name = entry[0..colon];
    const digits = entry[colon + 1 ..];
    const protocol: Protocol = if (std.ascii.eqlIgnoreCase(name, "UDP"))
        .udp
    else if (std.ascii.eqlIgnoreCase(name, "TCP"))
        .tcp
    else
        return error.InvalidTrackerPolicy;
    if (digits.len == 0 or digits.len > 5) return error.InvalidTrackerPolicy;
    for (digits) |byte| if (!std.ascii.isDigit(byte)) return error.InvalidTrackerPolicy;
    const port = std.fmt.parseInt(u16, digits, 10) catch return error.InvalidTrackerPolicy;
    if (port == 0) return error.InvalidTrackerPolicy;
    return .{ .protocol = protocol, .port = port };
}

fn duplicate(previous: []const Preference, preference: Preference) bool {
    for (previous) |item| {
        if (item.protocol == preference.protocol and item.port == preference.port) return true;
    }
    return false;
}

pub fn encode_query(transaction_id: u16, host: []const u8, output: []u8) Error![]const u8 {
    return dns.encode_text_query(transaction_id, host, output);
}

pub const Expected = struct { transaction_id: u16, host: []const u8 };

pub const Buffers = struct { text: []u8, preferences: []Preference };

pub const Decoded = struct { policy: Policy, ttl_seconds: ?u32 };

pub fn decode_response(packet: []const u8, expected: Expected, buffers: Buffers) Error!Policy {
    return (try decode_detailed(packet, expected, buffers)).policy;
}

pub fn decode_detailed(packet: []const u8, expected: Expected, buffers: Buffers) Error!Decoded {
    if (packet.len > dns.packet_bytes_max) return error.PacketTooLarge;
    if (packet.len < 12) return error.UnexpectedEof;
    if (read_u16(packet, 0) != expected.transaction_id) return error.TransactionMismatch;
    const flags = read_u16(packet, 2);
    if (flags & 0xf840 != 0x8000 or read_u16(packet, 4) != 1) return error.InvalidHeader;
    var question: [dns.name_bytes_max + 18]u8 = undefined;
    const query = try encode_query(expected.transaction_id, expected.host, &question);
    const question_bytes = query[12..];
    if (packet.len - 12 < question_bytes.len or
        !std.ascii.eqlIgnoreCase(packet[12..][0..question_bytes.len], question_bytes))
    {
        return error.QuestionMismatch;
    }
    if (flags & 0x0200 != 0) return error.TruncatedResponse;
    switch (flags & 15) {
        0 => {},
        3 => return error.NameNotFound,
        else => return error.NameServerFailure,
    }
    const answers = read_u16(packet, 6);
    if (answers > records_max) return error.TooManyRecords;
    return decode_answers(packet, 12 + question_bytes.len, answers, buffers);
}

fn decode_answers(packet: []const u8, start: usize, answers: u16, buffers: Buffers) Error!Decoded {
    var policy: ?Policy = null;
    var ttl_seconds: ?u32 = null;
    var position = start;
    for (0..answers) |_| {
        const owner_end = try skip_name(packet, position);
        if (packet.len - owner_end < 10) return error.UnexpectedEof;
        const kind = read_u16(packet, owner_end);
        const class = read_u16(packet, owner_end + 2);
        const length = read_u16(packet, owner_end + 8);
        const data = owner_end + 10;
        if (packet.len - data < length) return error.UnexpectedEof;
        position = data + length;
        if (kind != txt_type or class != 1) continue;
        const record_ttl_seconds = std.mem.readInt(u32, packet[owner_end + 4 ..][0..4], .big);
        ttl_seconds = @min(ttl_seconds orelse record_ttl_seconds, record_ttl_seconds);
        const text = try join_strings(packet[data..position], buffers.text);
        const parsed = try parse_text(text, buffers.preferences) orelse continue;
        if (policy != null) return error.ConflictingTrackerPolicy;
        policy = parsed;
    }
    return .{ .policy = policy orelse .unrestricted, .ttl_seconds = ttl_seconds };
}

fn join_strings(rdata: []const u8, output: []u8) Error![]const u8 {
    var read: usize = 0;
    var written: usize = 0;
    while (read < rdata.len) {
        const length = rdata[read];
        read += 1;
        if (rdata.len - read < length) return error.InvalidRecord;
        if (output.len - written < length or written + length > text_bytes_max) {
            return error.TrackerPolicyTooLarge;
        }
        @memcpy(output[written..][0..length], rdata[read..][0..length]);
        read += length;
        written += length;
    }
    return output[0..written];
}

fn skip_name(packet: []const u8, start: usize) Error!usize {
    var position = start;
    var labels: u8 = 0;
    while (true) {
        if (position >= packet.len) return error.UnexpectedEof;
        const length = packet[position];
        if (length & 0xc0 == 0xc0) {
            if (packet.len - position < 2) return error.UnexpectedEof;
            return position + 2;
        }
        if (length & 0xc0 != 0) return error.InvalidName;
        position += 1;
        if (length == 0) return position;
        if (labels == 127) return error.InvalidName;
        labels += 1;
        if (packet.len - position < length) return error.UnexpectedEof;
        position += length;
    }
}

fn read_u16(packet: []const u8, offset: usize) u16 {
    return std.mem.readInt(u16, packet[offset..][0..2], .big);
}

test "DNS tracker policy: BEP 34 records produce ordered preferences or denial" {
    var output: [4]Preference = undefined;
    const ordered = (try parse_text("BITTORRENT UDP:1234 TCP:80 udp:1234", &output)).?;
    try std.testing.expectEqual(@as(usize, 2), ordered.ordered.len);
    try std.testing.expectEqual(Protocol.udp, ordered.ordered[0].protocol);
    try std.testing.expectEqual(@as(u16, 1234), ordered.ordered[0].port);
    try std.testing.expectEqual(@as(?usize, 0), ordered.rank(.udp, 1234));
    try std.testing.expectEqual(@as(?usize, 1), ordered.rank(.tcp, 80));
    try std.testing.expectEqual(@as(?usize, null), ordered.rank(.tcp, 1234));
    const denied = (try parse_text("BITTORRENT DENY ALL", &output)).?;
    try std.testing.expect(denied == .deny_all);
    try std.testing.expectEqual(@as(?usize, null), denied.rank(.udp, 1));
    try std.testing.expect((try parse_text("v=spf1 -all", &output)) == null);
    try std.testing.expect((try parse_text("", &output)) == null);
    const unrestricted: Policy = .unrestricted;
    try std.testing.expectEqual(@as(?usize, 0), unrestricted.rank(.tcp, 443));
}

test "DNS tracker policy: malformed and oversized records reject explicitly" {
    var output: [2]Preference = undefined;
    for ([_][]const u8{
        "BITTORRENT",
        "BITTORRENT DENY",
        "BITTORRENT DENY SOME",
        "BITTORRENT DENY ALL UDP:1",
        "BITTORRENT UDP",
        "BITTORRENT UDP:",
        "BITTORRENT UDP:0",
        "BITTORRENT UDP:65536",
        "BITTORRENT UDP:+1",
        "BITTORRENT SCTP:1",
        "BITTORRENT UDP:000001",
    }) |text| {
        try std.testing.expectError(error.InvalidTrackerPolicy, parse_text(text, &output));
    }
    try std.testing.expectError(
        error.TrackerPolicyTooLarge,
        parse_text("BITTORRENT UDP:1 UDP:2 UDP:3", &output),
    );
}

fn test_response(packet: []u8, records: []const []const u8) ![]const u8 {
    const query = try encode_query(0x1234, "tracker.example", packet);
    std.mem.writeInt(u16, packet[2..4], 0x8180, .big);
    std.mem.writeInt(u16, packet[6..8], @intCast(records.len), .big);
    var writer: std.Io.Writer = .fixed(packet[query.len..]);
    for (records) |record| {
        try writer.writeAll("\xc0\x0c\x00\x10\x00\x01\x00\x00\x00\x3c");
        try writer.writeInt(u16, @intCast(record.len), .big);
        try writer.writeAll(record);
    }
    return packet[0 .. query.len + writer.end];
}

test "DNS tracker policy: TXT query codec round trips split strings and ignores others" {
    var query_bytes: [300]u8 = undefined;
    const query = try encode_query(7, "Tracker.Example", &query_bytes);
    try std.testing.expectEqual(txt_type, read_u16(query, query.len - 4));
    try std.testing.expectEqual(@as(u16, 1), read_u16(query, query.len - 2));
    var packet: [512]u8 = undefined;
    var text: [256]u8 = undefined;
    var preferences: [4]Preference = undefined;
    const buffers = Buffers{ .text = &text, .preferences = &preferences };
    const expected = Expected{ .transaction_id = 0x1234, .host = "tracker.example" };
    const source = try test_response(&packet, &.{
        "\x0bv=spf1 -all",
        "\x0bBITTORRENT \x09UDP:6969 \x06TCP:80",
    });
    const policy = try decode_response(source, expected, buffers);
    try std.testing.expectEqual(@as(usize, 2), policy.ordered.len);
    try std.testing.expectEqual(@as(?usize, 1), policy.rank(.tcp, 80));
    const none = try test_response(&packet, &.{"\x05hello"});
    try std.testing.expect((try decode_response(none, expected, buffers)) == .unrestricted);
    const denied = try test_response(&packet, &.{"\x13BITTORRENT DENY ALL"});
    try std.testing.expect((try decode_response(denied, expected, buffers)) == .deny_all);
    const detailed = try decode_detailed(denied, expected, buffers);
    try std.testing.expectEqual(@as(?u32, 60), detailed.ttl_seconds);
    const empty = try test_response(&packet, &.{});
    try std.testing.expectEqual(@as(?u32, null), (try decode_detailed(
        empty,
        expected,
        buffers,
    )).ttl_seconds);
}

test "DNS tracker policy: hostile TXT responses reject before exposing policy" {
    var packet: [512]u8 = undefined;
    var text: [256]u8 = undefined;
    var preferences: [4]Preference = undefined;
    const buffers = Buffers{ .text = &text, .preferences = &preferences };
    const expected = Expected{ .transaction_id = 0x1234, .host = "tracker.example" };
    const conflicting = try test_response(&packet, &.{
        "\x13BITTORRENT DENY ALL",
        "\x10BITTORRENT TCP:1",
    });
    try std.testing.expectError(
        error.ConflictingTrackerPolicy,
        decode_response(conflicting, expected, buffers),
    );
    const overrun = try test_response(&packet, &.{"\x09BITTORRENT"});
    try std.testing.expectError(error.InvalidRecord, decode_response(overrun, expected, buffers));
    const valid = try test_response(&packet, &.{"\x13BITTORRENT DENY ALL"});
    for (0..valid.len) |length| {
        if (decode_response(valid[0..length], expected, buffers)) |_| {
            return error.TestUnexpectedResult;
        } else |_| {}
    }
    try std.testing.expectError(error.TransactionMismatch, decode_response(valid, .{
        .transaction_id = 1,
        .host = "tracker.example",
    }, buffers));
    try std.testing.expectError(error.QuestionMismatch, decode_response(valid, .{
        .transaction_id = 0x1234,
        .host = "other.example",
    }, buffers));
    packet[3] = 0x83;
    try std.testing.expectError(error.NameNotFound, decode_response(valid, expected, buffers));
}

test "DNS tracker policy: fuzz hostile TXT packets stay within caller buffers" {
    try std.testing.fuzz({}, fuzz_decode, .{});
}

fn fuzz_decode(_: void, smith: *std.testing.Smith) !void {
    var packet: [512]u8 = undefined;
    var length = smith.index(packet.len + 1);
    for (packet[0..length]) |*byte| byte.* = smith.value(u8);
    if (smith.value(bool)) {
        const base = test_response(&packet, &.{"\x10BITTORRENT UDP:1"}) catch return;
        length = @max(length, base.len);
    }
    var text: [64]u8 = undefined;
    var preferences: [4]Preference = undefined;
    const policy = decode_response(packet[0..length], .{
        .transaction_id = 0x1234,
        .host = "tracker.example",
    }, .{ .text = &text, .preferences = &preferences }) catch return;
    if (policy == .ordered) try std.testing.expect(policy.ordered.len <= preferences.len);
}
