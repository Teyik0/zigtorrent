const std = @import("std");
const packet = @import("packet.zig");

pub const reports_max = 8;
pub const cookie_bytes_max = 512;
pub const Range = struct { start: u32, end: u32 };
pub const Parsed = struct {
    bytes: []const u8,
    cookie: ?Range = null,
    reports: [reports_max]Range = undefined,
    reports_count: u8 = 0,
    seen: u8 = 0,
    reconfiguration: bool = false,

    pub fn value(self: *const Parsed, range: Range) []const u8 {
        return self.bytes[range.start..range.end];
    }
};

pub fn parse(bytes: []const u8, options: struct { acknowledgement: bool }) !Parsed {
    if (bytes.len > packet.packet_bytes_max) return error.SctpParametersTooLarge;
    var result: Parsed = .{ .bytes = bytes };
    var offset: usize = 0;
    var count: usize = 0;
    while (offset < bytes.len) {
        if (count == packet.parameters_max) return error.SctpParametersFull;
        count += 1;
        if (bytes.len - offset < 4) return error.SctpTruncated;
        const kind = std.mem.readInt(u16, bytes[offset..][0..2], .big);
        const length = std.mem.readInt(u16, bytes[offset + 2 ..][0..2], .big);
        if (length < 4) return error.SctpInvalidLength;
        if (length > bytes.len - offset) return error.SctpTruncated;
        const range: Range = .{ .start = @intCast(offset), .end = @intCast(offset + length) };
        if (!try known(&result, kind, range, options.acknowledgement)) {
            const action = packet.parameter_action(kind);
            if (action == .stop_report or action == .skip_report) {
                if (result.reports_count == reports_max) return error.SctpReportsFull;
                result.reports[result.reports_count] = range;
                result.reports_count += 1;
            }
            if (action == .stop or action == .stop_report) break;
        }
        if (length == bytes.len - offset) break;
        const padded = (@as(usize, length) + 3) & ~@as(usize, 3);
        if (padded > bytes.len - offset) return error.SctpTruncated;
        offset += padded;
    }
    return result;
}

fn known(result: *Parsed, kind: u16, range: Range, acknowledgement: bool) !bool {
    if (kind == 5 or kind == 6 or kind == 11 or kind == 12)
        return error.SctpAddressParameterForbidden;
    const mask: u8 = switch (kind) {
        7 => if (acknowledgement) 1 else return false,
        9 => 2,
        0x8000 => 4,
        0x8008 => 8,
        0xc000 => 16,
        8 => return true,
        else => return false,
    };
    if (result.seen & mask != 0) return error.SctpDuplicateParameter;
    result.seen |= mask;
    const value = result.bytes[range.start + 4 .. range.end];
    switch (kind) {
        7 => {
            if (value.len == 0 or value.len > cookie_bytes_max) return error.SctpInvalidCookie;
            result.cookie = .{ .start = range.start + 4, .end = range.end };
        },
        9 => if (value.len != 4) return error.SctpInvalidParameter,
        0x8000, 0xc000 => if (value.len != 0) return error.SctpInvalidParameter,
        0x8008 => {
            if (value.len == 0 or value.len > 32) return error.SctpInvalidParameter;
            result.reconfiguration = std.mem.indexOfScalar(u8, value, 130) != null;
        },
        else => {},
    }
    return true;
}

test "SCTP parameters: unknown actions stop skip and report without reading ignored suffix" {
    for ([_]u16{ 0x0010, 0x4010, 0x8010, 0xc010 }) |kind| {
        var body: [16]u8 = undefined;
        std.mem.writeInt(u16, body[0..2], kind, .big);
        body[2..4].* = .{ 0, 4 };
        body[4..8].* = .{ 0, 7, 0, 5 };
        body[8] = 9;
        const parsed = try parse(body[0..9], .{ .acknowledgement = true });
        const skips = packet.parameter_action(kind) == .skip or
            packet.parameter_action(kind) == .skip_report;
        try std.testing.expectEqual(skips, parsed.cookie != null);
        const reports = packet.parameter_action(kind) == .stop_report or
            packet.parameter_action(kind) == .skip_report;
        try std.testing.expectEqual(@as(u8, if (reports) 1 else 0), parsed.reports_count);
    }
    const ignored = try parse("\x00\x10\x00\x04\xff", .{ .acknowledgement = true });
    try std.testing.expect(ignored.cookie == null);
}

test "SCTP parameters: duplicates address parameters and bounded cookie values reject" {
    try std.testing.expectError(error.SctpDuplicateParameter, parse(
        "\xc0\x00\x00\x04\xc0\x00\x00\x04",
        .{ .acknowledgement = false },
    ));
    try std.testing.expectError(error.SctpAddressParameterForbidden, parse(
        "\x00\x05\x00\x04",
        .{ .acknowledgement = false },
    ));
    try std.testing.expectError(error.SctpInvalidCookie, parse(
        "\x00\x07\x00\x04",
        .{ .acknowledgement = true },
    ));
}
