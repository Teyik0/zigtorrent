const std = @import("std");
const Io = std.Io;
const endpoint = @import("../net/endpoint.zig");

pub const url_bytes_max = 2048;
pub const url_data_bytes_max = 1024;

pub const Error = error{
    TrackerUrlTooLarge,
    UnsupportedTrackerScheme,
    InvalidTrackerUrl,
    InvalidPort,
};

pub const Udp = struct {
    host: []const u8,
    port: u16,
    url_data: []const u8,
    literal: ?Io.net.IpAddress,

    pub fn eql(self: Udp, other: Udp) bool {
        if (self.port != other.port or !std.mem.eql(u8, self.url_data, other.url_data)) {
            return false;
        }
        if (self.literal) |address| {
            const second = other.literal orelse return false;
            return address.eql(&second);
        }
        return other.literal == null and std.ascii.eqlIgnoreCase(self.host, other.host);
    }
};

pub fn parse_udp(source: []const u8) Error!Udp {
    if (source.len > url_bytes_max) return error.TrackerUrlTooLarge;
    if (!std.ascii.startsWithIgnoreCase(source, "udp://")) {
        return error.UnsupportedTrackerScheme;
    }
    for (source) |byte| {
        if (byte <= 0x20 or byte >= 0x7f or byte == '#' or byte == '\\') {
            return error.InvalidTrackerUrl;
        }
    }
    const start = 6;
    const end = std.mem.indexOfAnyPos(u8, source, start, "/?") orelse source.len;
    const authority = source[start..end];
    if (authority.len == 0 or std.mem.indexOfScalar(u8, authority, '@') != null) {
        return error.InvalidTrackerUrl;
    }
    const parsed = endpoint.parse(authority) catch |err| switch (err) {
        error.InvalidPort => return error.InvalidPort,
        else => return error.InvalidTrackerUrl,
    };
    const url_data = source[end..];
    if (url_data.len > url_data_bytes_max) return error.TrackerUrlTooLarge;
    try validate_escapes(url_data);
    return .{
        .host = parsed.host,
        .port = parsed.port,
        .url_data = url_data,
        .literal = parsed.literal,
    };
}

fn validate_escapes(source: []const u8) Error!void {
    var index: usize = 0;
    while (index < source.len) : (index += 1) {
        if (source[index] != '%') continue;
        if (source.len - index < 3) return error.InvalidTrackerUrl;
        _ = std.fmt.charToDigit(source[index + 1], 16) catch return error.InvalidTrackerUrl;
        _ = std.fmt.charToDigit(source[index + 2], 16) catch return error.InvalidTrackerUrl;
        index += 2;
    }
}

test "tracker URL: borrowed literal hosts paths queries and DNS names" {
    const source = "UDP://127.0.0.1:80/announce?auth=a%2Bb";
    const tracker = try parse_udp(source);
    try std.testing.expectEqualStrings("/announce?auth=a%2Bb", tracker.url_data);
    try std.testing.expect(tracker.literal != null);
    try std.testing.expectEqual(@intFromPtr(source.ptr) + 6, @intFromPtr(tracker.host.ptr));
    const ipv6 = try parse_udp("udp://[::1]:6969");
    try std.testing.expectEqual(@as(u16, 6969), ipv6.literal.?.getPort());
    const named = try parse_udp("udp://tracker.example:80?token=x");
    try std.testing.expect(named.literal == null);
    try std.testing.expectEqualStrings("tracker.example", named.host);
    try std.testing.expect(named.eql(try parse_udp("udp://TRACKER.EXAMPLE:80?token=x")));
    try std.testing.expect(!named.eql(try parse_udp("udp://tracker.example:80?token=y")));
}

test "tracker URL: hostile authorities ports escapes and capacities" {
    const invalid = [_][]const u8{
        "udp://",
        "udp://:80",
        "udp://host",
        "udp://host:0",
        "udp://host:+1",
        "udp://host:65536",
        "udp://host:80:9",
        "udp://[::1:80",
        "udp://[::1]",
        "udp://a@host:80",
        "udp://host:80/#x",
        "udp://host:80/has space",
        "udp://host:80/\\x",
        "udp://host:80/%",
        "udp://host:80/%+1",
        "udp://h%6fst:80",
        "udp://[not-ipv6]:80",
    };
    for (invalid) |source| {
        if (parse_udp(source)) |_| return error.TestUnexpectedResult else |_| {}
    }
    try std.testing.expectError(error.UnsupportedTrackerScheme, parse_udp("https://host:80"));
    var oversized: [url_bytes_max + 1]u8 = @splat('a');
    try std.testing.expectError(error.TrackerUrlTooLarge, parse_udp(&oversized));
}

test "tracker URL: fuzz bounded untrusted URL bytes" {
    try std.testing.fuzz({}, fuzz_url, .{});
}

fn fuzz_url(_: void, smith: *std.testing.Smith) !void {
    var source: [512]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&source);
    if (smith.value(bool)) try writer.writeAll("udp://");
    for (0..smith.index(256)) |_| try writer.writeByte(smith.value(u8));
    const parsed = parse_udp(writer.buffered()) catch return;
    try std.testing.expect(parsed.port != 0);
    try std.testing.expect(parsed.url_data.len <= url_data_bytes_max);
    try std.testing.expect(parsed.eql(try parse_udp(writer.buffered())));
}
