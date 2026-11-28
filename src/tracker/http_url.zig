const std = @import("std");
const Io = std.Io;
const endpoint = @import("../net/endpoint.zig");

pub const url_bytes_max = 2048;
pub const target_bytes_max = 1024;

pub const Http = struct {
    host: []const u8,
    port: u16,
    literal: ?Io.net.IpAddress,
    target: []const u8,
    authority: []const u8,
    secure: bool = false,

    pub fn validate(self: Http) !void {
        var source: [url_bytes_max]u8 = undefined;
        const encoded = std.fmt.bufPrint(&source, "{s}://{s}{s}", .{
            if (self.secure) "https" else "http", self.authority, self.target,
        }) catch return error.InvalidTrackerUrl;
        const checked = try parse(encoded);
        if (!checked.eql(self)) return error.InvalidTrackerUrl;
    }

    pub fn eql(self: Http, other: Http) bool {
        const first: endpoint.Endpoint = .{
            .host = self.host,
            .port = self.port,
            .literal = self.literal,
        };
        const second: endpoint.Endpoint = .{
            .host = other.host,
            .port = other.port,
            .literal = other.literal,
        };
        return self.secure == other.secure and first.eql(second) and
            std.mem.eql(u8, self.target, other.target);
    }
};

pub fn parse(source: []const u8) !Http {
    if (source.len > url_bytes_max) return error.TrackerUrlTooLarge;
    const secure = std.ascii.startsWithIgnoreCase(source, "https://");
    if (!secure and !std.ascii.startsWithIgnoreCase(source, "http://")) {
        return error.UnsupportedTrackerScheme;
    }
    const scheme_len: usize = if (secure) 8 else 7;
    for (source) |byte| {
        if (byte <= 32 or byte >= 127 or byte == '#' or byte == '\\') {
            return error.InvalidTrackerUrl;
        }
    }
    const end = std.mem.indexOfAnyPos(u8, source, scheme_len, "/?") orelse source.len;
    const authority = source[scheme_len..end];
    if (authority.len == 0 or std.mem.indexOfScalar(u8, authority, '@') != null) {
        return error.InvalidTrackerUrl;
    }
    const target = if (end == source.len) "/" else source[end..];
    if (target.len > target_bytes_max) return error.TrackerUrlTooLarge;
    try validate_escapes(target);
    try validate_query(target);
    const parsed = try parse_authority(authority, if (secure) 443 else 80);
    return .{
        .host = parsed.host,
        .port = parsed.port,
        .literal = parsed.literal,
        .target = target,
        .authority = authority,
        .secure = secure,
    };
}

fn parse_authority(authority: []const u8, default_port: u16) !endpoint.Endpoint {
    const bracketed = authority[0] == '[';
    const close = if (bracketed)
        std.mem.indexOfScalar(u8, authority, ']') orelse return error.InvalidTrackerUrl
    else
        null;
    var explicit = std.mem.indexOfScalar(u8, authority, ':') != null;
    if (close) |index| explicit = index + 1 < authority.len;
    if (explicit) return endpoint.parse(authority) catch |err| switch (err) {
        error.InvalidPort => return error.InvalidPort,
        else => return error.InvalidTrackerUrl,
    };
    const host = if (close) |index| authority[1..index] else authority;
    if (host.len == 0 or std.mem.indexOfScalar(u8, host, '%') != null) {
        return error.InvalidTrackerUrl;
    }
    const literal: ?Io.net.IpAddress = if (bracketed)
        Io.net.IpAddress.parseIp6(host, default_port) catch return error.InvalidTrackerUrl
    else
        Io.net.IpAddress.parseIp4(host, default_port) catch null;
    if (literal == null) _ = Io.net.HostName.init(host) catch return error.InvalidTrackerUrl;
    return .{ .host = host, .port = default_port, .literal = literal };
}

fn validate_query(target: []const u8) !void {
    const separator = std.mem.indexOfScalar(u8, target, '?') orelse return;
    var parameters = std.mem.splitScalar(u8, target[separator + 1 ..], '&');
    while (parameters.next()) |parameter| {
        const end = std.mem.indexOfScalar(u8, parameter, '=') orelse parameter.len;
        if (try reserved_key(parameter[0..end])) return error.InvalidTrackerUrl;
    }
}

fn reserved_key(source: []const u8) !bool {
    var key: [32]u8 = undefined;
    var length: usize = 0;
    var offset: usize = 0;
    while (offset < source.len) : (offset += 1) {
        if (length == key.len) return false;
        var byte = source[offset];
        if (byte == '%') {
            if (source.len - offset < 3) return error.InvalidTrackerUrl;
            const first = std.fmt.charToDigit(source[offset + 1], 16) catch
                return error.InvalidTrackerUrl;
            const second = std.fmt.charToDigit(source[offset + 2], 16) catch
                return error.InvalidTrackerUrl;
            byte = first * 16 + second;
            offset += 2;
        }
        key[length] = byte;
        length += 1;
    }
    for ([_][]const u8{
        "info_hash", "peer_id", "port",    "uploaded",   "downloaded",
        "left",      "event",   "compact", "key",        "numwant",
        "ip",        "ipv4",    "ipv6",    "no_peer_id",
    }) |name| {
        if (std.ascii.eqlIgnoreCase(key[0..length], name)) return true;
    }
    return false;
}

pub const AddressParameters = struct {
    ipv4: ?[4]u8 = null,
    ipv6: ?[16]u8 = null,
};

pub fn write_address_parameters(writer: *Io.Writer, addresses: AddressParameters) !void {
    if (addresses.ipv4) |bytes| {
        try writer.print("&ipv4={d}.{d}.{d}.{d}", .{ bytes[0], bytes[1], bytes[2], bytes[3] });
    }
    if (addresses.ipv6) |bytes| {
        try writer.writeAll("&ipv6=");
        for (0..8) |group| {
            if (group != 0) try writer.writeAll("%3A");
            const value = std.mem.readInt(u16, bytes[group * 2 ..][0..2], .big);
            try writer.print("{x}", .{value});
        }
    }
}

fn validate_escapes(source: []const u8) !void {
    var index: usize = 0;
    while (index < source.len) : (index += 1) {
        if (source[index] != '%') continue;
        if (source.len - index < 3) return error.InvalidTrackerUrl;
        _ = std.fmt.charToDigit(source[index + 1], 16) catch return error.InvalidTrackerUrl;
        _ = std.fmt.charToDigit(source[index + 2], 16) catch return error.InvalidTrackerUrl;
        index += 2;
    }
}

test "HTTP URL: defaults authority literals queries and borrowed data" {
    const url = try parse("http://example.test?pass=x%2By");
    try std.testing.expectEqual(@as(u16, 80), url.port);
    try std.testing.expectEqualStrings("?pass=x%2By", url.target);
    try std.testing.expectEqualStrings("example.test", url.authority);
    try std.testing.expect(url.literal == null);
    try std.testing.expect(url.eql(try parse("HTTP://EXAMPLE.TEST:80?pass=x%2By")));
    try std.testing.expectEqualStrings("/", (try parse("http://127.0.0.1")).target);
    try std.testing.expectEqualStrings("::1", (try parse("http://[::1]/announce")).host);
    try std.testing.expectEqual(@as(u16, 81), (try parse("http://[::1]:81/a")).port);
}

test "HTTP URL: hostile authorities escaped injection and unsupported schemes" {
    for ([_][]const u8{
        "http://",      "http://@a",         "http://a:0",  "http://a:+1",  "http://a:65536",
        "http://[::1",  "http://[::1]a",     "http://::1",  "http://a/%",   "http://a/%GG",
        "http://a/a b", "http://a/a\r\nx:y", "http://a/#x", "http://a/\\b", "http://a%20b",
    }) |source| {
        if (parse(source)) |_| return error.TestUnexpectedResult else |_| {}
    }
    try std.testing.expectError(error.UnsupportedTrackerScheme, parse("wss://example/a"));
}

test "HTTP URL: bounded hostile URL fuzz preserves validated borrowed components" {
    try std.testing.fuzz({}, fuzz_url, .{});
}

fn fuzz_url(_: void, smith: *std.testing.Smith) !void {
    var bytes: [512]u8 = undefined;
    var writer: Io.Writer = .fixed(&bytes);
    if (smith.value(bool)) {
        try writer.writeAll(if (smith.value(bool)) "http://" else "https://");
    }
    for (0..smith.index(256)) |_| try writer.writeByte(smith.value(u8));
    const url = parse(writer.buffered()) catch return;
    try url.validate();
    try std.testing.expect(url.port > 0);
    try std.testing.expect(url.target.len <= target_bytes_max);
    try std.testing.expect(url.eql(try parse(writer.buffered())));
}

test "HTTP URL: reserved query names reject once decoded before any request" {
    for ([_][]const u8{
        "http://localhost/a?info_hash=x",
        "http://localhost/a?%69nfo_hash=x",
        "http://localhost/a?PEER_ID=x",
        "http://localhost/a?pass=secret&%65%76%65%6e%74=started",
        "http://localhost/a?port=80",
        "http://localhost/a?uploaded=0",
        "http://localhost/a?downloaded=0",
        "http://localhost/a?left=0",
        "http://localhost/a?compact=1",
        "http://localhost/a?key=1",
        "http://localhost/a?numwant=1",
        "http://localhost/a?event",
        "http://localhost/a?no_peer_id=1",
        "http://localhost/a?ipv6=1",
        "http://localhost/a?pa%",
    }) |source| {
        try std.testing.expectError(error.InvalidTrackerUrl, parse(source));
    }
    const allowed = try parse("http://localhost/pass/secret?pass=x%2By&token=abc");
    try std.testing.expectEqualStrings("/pass/secret?pass=x%2By&token=abc", allowed.target);
    _ = try parse("http://localhost/a?info_hash_extra=value&%2569nfo_hash=once");
}

test "HTTP URL: HTTPS defaults identity and validation retain scheme" {
    const secure = try parse("HTTPS://Example.test/announce?pass=secret");
    try std.testing.expect(secure.secure);
    try std.testing.expectEqual(@as(u16, 443), secure.port);
    try secure.validate();
    try std.testing.expect(secure.eql(try parse("https://example.test:443/announce?pass=secret")));
    try std.testing.expect(!secure.eql(try parse("http://example.test:443/announce?pass=secret")));
    const literal = try parse("https://[::1]/announce");
    try std.testing.expectEqual(@as(u16, 443), literal.literal.?.getPort());
    try literal.validate();
    const explicit = try parse("https://127.0.0.1:8443/announce");
    try std.testing.expectEqual(@as(u16, 8443), explicit.port);
    try explicit.validate();
}

test "HTTP URL: BEP 7 address parameters encode IPv4 and colon-escaped IPv6" {
    var bytes: [128]u8 = undefined;
    var writer: Io.Writer = .fixed(&bytes);
    try write_address_parameters(&writer, .{
        .ipv4 = .{ 192, 0, 2, 7 },
        .ipv6 = .{ 0x20, 0x01, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xab, 0xcd },
    });
    try std.testing.expectEqualStrings(
        "&ipv4=192.0.2.7&ipv6=2001%3Adb8%3A0%3A0%3A0%3A0%3A0%3Aabcd",
        writer.buffered(),
    );
    writer.end = 0;
    try write_address_parameters(&writer, .{});
    try std.testing.expectEqual(@as(usize, 0), writer.buffered().len);
}
