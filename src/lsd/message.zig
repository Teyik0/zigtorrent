const std = @import("std");

pub const bytes_max = 1400;
pub const hashes_max = 20;
pub const headers_max = 32;
pub const cookie_bytes_max = 64;
pub const multicast_port: u16 = 6771;
pub const Family = enum { ip4, ip6 };
pub const Announce = struct {
    family: Family,
    port: u16,
    info_hashes: []const [20]u8,
    cookie: ?[]const u8 = null,
};
const request_line = "BT-SEARCH * HTTP/1.1";

pub fn host(family: Family) []const u8 {
    return switch (family) {
        .ip4 => "239.192.152.143:6771",
        .ip6 => "[ff15::efc0:988f]:6771",
    };
}

const Cursor = struct {
    source: []const u8,
    offset: usize = 0,

    fn line(self: *Cursor) ![]const u8 {
        const remaining = self.source[self.offset..];
        const end = std.mem.indexOf(u8, remaining, "\r\n") orelse
            return error.TruncatedLsdPacket;
        self.offset += end + 2;
        return remaining[0..end];
    }

    fn finish(self: *const Cursor) !void {
        const remaining = self.source[self.offset..];
        if (remaining.len != 0 and !std.mem.eql(u8, remaining, "\r\n"))
            return error.TrailingLsdData;
    }
};

const Headers = struct {
    family: ?Family = null,
    port: ?u16 = null,
    cookie: ?[]const u8 = null,
    hashes: [][20]u8,
    hashes_len: usize = 0,

    fn apply(self: *Headers, line: []const u8) !void {
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse
            return error.InvalidLsdHeader;
        const name = line[0..colon];
        if (name.len == 0) return error.InvalidLsdHeader;
        for (name) |byte| if (!header_token(byte)) return error.InvalidLsdHeader;
        const value = std.mem.trim(u8, line[colon + 1 ..], " \t");
        try validate_value(value);
        if (std.ascii.eqlIgnoreCase(name, "Host")) {
            if (self.family != null) return error.DuplicateLsdHeader;
            self.family = if (std.ascii.eqlIgnoreCase(value, host(.ip4)))
                .ip4
            else if (std.ascii.eqlIgnoreCase(value, host(.ip6)))
                .ip6
            else
                return error.InvalidLsdHost;
        } else if (std.ascii.eqlIgnoreCase(name, "Port")) {
            if (self.port != null) return error.DuplicateLsdHeader;
            self.port = try decode_port(value);
        } else if (std.ascii.eqlIgnoreCase(name, "Cookie")) {
            if (self.cookie != null) return error.DuplicateLsdHeader;
            if (value.len > cookie_bytes_max) return error.LsdCookieTooLarge;
            self.cookie = value;
        } else if (std.ascii.eqlIgnoreCase(name, "Infohash")) {
            try self.add_hash(value);
        }
    }

    fn add_hash(self: *Headers, value: []const u8) !void {
        if (value.len != 40) return error.InvalidLsdInfoHash;
        if (self.hashes_len == hashes_max) return error.TooManyLsdHashes;
        if (self.hashes_len == self.hashes.len) return error.BufferTooSmall;
        var hash: [20]u8 = undefined;
        _ = std.fmt.hexToBytes(&hash, value) catch return error.InvalidLsdInfoHash;
        self.hashes[self.hashes_len] = hash;
        self.hashes_len += 1;
    }

    fn announce(self: *const Headers) !Announce {
        if (self.hashes_len == 0) return error.MissingLsdInfoHash;
        return .{
            .family = self.family orelse return error.MissingLsdHost,
            .port = self.port orelse return error.MissingLsdPort,
            .cookie = self.cookie,
            .info_hashes = self.hashes[0..self.hashes_len],
        };
    }
};

fn header_token(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or
        std.mem.indexOfScalar(u8, "!#$%&'*+-.^_`|~", byte) != null;
}

fn validate_value(value: []const u8) !void {
    for (value) |byte| {
        if ((byte < 32 and byte != '\t') or byte == 127) return error.InvalidLsdHeader;
    }
}

fn decode_port(value: []const u8) !u16 {
    if (value.len == 0 or value.len > 5) return error.InvalidLsdPort;
    var port: u32 = 0;
    for (value) |byte| {
        if (byte < '0' or byte > '9') return error.InvalidLsdPort;
        port = port * 10 + byte - '0';
    }
    if (port == 0 or port > std.math.maxInt(u16)) return error.InvalidLsdPort;
    return @intCast(port);
}

pub fn decode(source: []const u8, hashes: [][20]u8) !Announce {
    if (source.len > bytes_max) return error.LsdPacketTooLarge;
    const destination = hashes[0..@min(hashes.len, hashes_max)];
    if (overlaps(source, std.mem.sliceAsBytes(destination))) return error.OverlappingBuffers;
    var cursor: Cursor = .{ .source = source };
    if (!std.mem.eql(u8, try cursor.line(), request_line)) return error.InvalidLsdRequest;
    var headers: Headers = .{ .hashes = destination };
    for (0..headers_max + 1) |index| {
        const line = try cursor.line();
        if (line.len == 0) {
            try cursor.finish();
            return headers.announce();
        }
        if (index == headers_max) return error.TooManyLsdHeaders;
        try headers.apply(line);
    }
    return error.TooManyLsdHeaders;
}

fn encoded_length(value: Announce) !usize {
    if (value.port == 0) return error.InvalidLsdPort;
    if (value.info_hashes.len == 0) return error.MissingLsdInfoHash;
    if (value.info_hashes.len > hashes_max) return error.TooManyLsdHashes;
    var length: usize = request_line.len + 2 + 6 + host(value.family).len + 2 + 6 + 2 + 4;
    var port = value.port;
    while (port != 0) : (port /= 10) length += 1;
    length += value.info_hashes.len * (10 + 40 + 2);
    if (value.cookie) |cookie| {
        if (cookie.len > cookie_bytes_max) return error.LsdCookieTooLarge;
        try validate_value(cookie);
        if (std.mem.trim(u8, cookie, " \t").len != cookie.len) return error.InvalidLsdCookie;
        length += 8 + cookie.len + 2;
    }
    if (length > bytes_max) return error.LsdPacketTooLarge;
    return length;
}

fn overlaps(left: []const u8, right: []const u8) bool {
    if (left.len == 0 or right.len == 0) return false;
    const a = @intFromPtr(left.ptr);
    const b = @intFromPtr(right.ptr);
    return if (a <= b) b - a < left.len else a - b < right.len;
}

pub fn encode(value: Announce, output: []u8) ![]const u8 {
    const length = try encoded_length(value);
    if (output.len < length) return error.BufferTooSmall;
    const destination = output[0..length];
    if (overlaps(destination, std.mem.sliceAsBytes(value.info_hashes)))
        return error.OverlappingBuffers;
    if (value.cookie) |cookie| {
        if (overlaps(destination, cookie)) return error.OverlappingBuffers;
    }
    var writer: std.Io.Writer = .fixed(destination);
    writer.print("{s}\r\nHost: {s}\r\nPort: {d}\r\n", .{
        request_line, host(value.family), value.port,
    }) catch return error.BufferTooSmall;
    for (value.info_hashes) |hash| {
        const hex = std.fmt.bytesToHex(&hash, .lower);
        writer.print("Infohash: {s}\r\n", .{hex}) catch return error.BufferTooSmall;
    }
    if (value.cookie) |cookie|
        writer.print("cookie: {s}\r\n", .{cookie}) catch return error.BufferTooSmall;
    writer.writeAll("\r\n\r\n") catch return error.BufferTooSmall;
    return writer.buffered();
}

const sample_hashes: [2][20]u8 = .{ @splat(0x12), @splat(0xab) };

test "LSD message: multiple hashes port bounds and both groups roundtrip without allocation" {
    for ([_]Family{ .ip4, .ip6 }) |family| {
        for ([_]u16{ 1, 6771, 65535 }) |port| {
            var output: [bytes_max]u8 = undefined;
            const packet = try encode(.{
                .family = family,
                .port = port,
                .info_hashes = &sample_hashes,
                .cookie = "local-cookie",
            }, &output);
            try std.testing.expectEqual(try encoded_length(.{
                .family = family,
                .port = port,
                .info_hashes = &sample_hashes,
                .cookie = "local-cookie",
            }), packet.len);
            var hashes: [hashes_max][20]u8 = undefined;
            const value = try decode(packet, &hashes);
            try std.testing.expectEqual(family, value.family);
            try std.testing.expectEqual(port, value.port);
            try std.testing.expectEqualSlices([20]u8, &sample_hashes, value.info_hashes);
            try std.testing.expectEqualStrings("local-cookie", value.cookie.?);
            try std.testing.expect(@intFromPtr(value.cookie.?.ptr) >= @intFromPtr(packet.ptr));
            try std.testing.expect(@intFromPtr(value.cookie.?.ptr) <
                @intFromPtr(packet.ptr) + packet.len);
        }
    }
}

const fixture_prefix = "BT-SEARCH * HTTP/1.1\r\nHost: 239.192.152.143:6771\r\nPort: 6771\r\n";
const fixture_hash = "Infohash: 1212121212121212121212121212121212121212\r\n";

test "LSD message: case insensitive fields unknown extensions and absent cookie are accepted" {
    const packet = "BT-SEARCH * HTTP/1.1\r\nhOsT: [FF15::EFC0:988F]:6771\r\n" ++
        "pOrT:\t65535\t\r\nX-New-Extension: ignored\r\n" ++
        "iNfOhAsH: ABABABABABABABABABABABABABABABABABABABAB\r\n\r\n";
    var hashes: [1][20]u8 = undefined;
    const value = try decode(packet, &hashes);
    try std.testing.expectEqual(Family.ip6, value.family);
    try std.testing.expectEqual(@as(u16, 65535), value.port);
    try std.testing.expectEqual(@as(?[]const u8, null), value.cookie);
    try std.testing.expectEqualSlices(u8, &sample_hashes[1], &value.info_hashes[0]);
    try std.testing.expectEqual(@intFromPtr(&hashes), @intFromPtr(value.info_hashes.ptr));
}

test "LSD message: missing duplicated malformed and smuggled fields fail explicitly" {
    var hashes: [hashes_max][20]u8 = undefined;
    const missing = fixture_prefix ++ "\r\n";
    try std.testing.expectError(error.MissingLsdInfoHash, decode(missing, &hashes));
    try std.testing.expectError(error.MissingLsdHost, decode(
        "BT-SEARCH * HTTP/1.1\r\nPort: 1\r\n" ++ fixture_hash ++ "\r\n",
        &hashes,
    ));
    try std.testing.expectError(error.MissingLsdPort, decode(
        "BT-SEARCH * HTTP/1.1\r\nHost: 239.192.152.143:6771\r\n" ++ fixture_hash ++ "\r\n",
        &hashes,
    ));
    inline for (.{ "Port: 6771", "Host: 239.192.152.143:6771" }) |line| {
        try std.testing.expectError(error.DuplicateLsdHeader, decode(
            fixture_prefix ++ line ++ "\r\n" ++ fixture_hash ++ "\r\n",
            &hashes,
        ));
    }
    try std.testing.expectError(error.DuplicateLsdHeader, decode(
        fixture_prefix ++ fixture_hash ++ "Cookie: a\r\nCOOKIE: b\r\n\r\n",
        &hashes,
    ));
    inline for (.{ "", "0", "-1", "+1", "65536", "655350", "1x" }) |port| {
        try std.testing.expectError(error.InvalidLsdPort, decode(
            "BT-SEARCH * HTTP/1.1\r\nHost: 239.192.152.143:6771\r\nPort: " ++
                port ++ "\r\n" ++ fixture_hash ++ "\r\n",
            &hashes,
        ));
    }
    try std.testing.expectError(error.InvalidLsdInfoHash, decode(
        fixture_prefix ++ "Infohash: 121212121212121212121212121212121212121g\r\n\r\n",
        &hashes,
    ));
    try std.testing.expectError(error.InvalidLsdHeader, decode(
        fixture_prefix ++ fixture_hash ++ " folded: value\r\n\r\n",
        &hashes,
    ));
    try std.testing.expectError(error.InvalidLsdHeader, decode(
        fixture_prefix ++ fixture_hash ++ "Cookie: bad\x00value\r\n\r\n",
        &hashes,
    ));
    try std.testing.expectError(error.TrailingLsdData, decode(
        fixture_prefix ++ fixture_hash ++ "\r\nbody",
        &hashes,
    ));
    try std.testing.expectError(error.TruncatedLsdPacket, decode(
        fixture_prefix ++ fixture_hash,
        &hashes,
    ));
}

test "LSD message: packet hash header and caller storage limits are enforced" {
    var hashes: [hashes_max + 1][20]u8 = @splat(@splat(0x6a));
    const oversized: [bytes_max + 1]u8 = @splat('x');
    try std.testing.expectError(error.LsdPacketTooLarge, decode(&oversized, &hashes));
    try std.testing.expectError(error.BufferTooSmall, decode(
        fixture_prefix ++ fixture_hash ++ "\r\n",
        hashes[0..0],
    ));
    var packet: [bytes_max]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&packet);
    try writer.writeAll(fixture_prefix);
    for (0..hashes_max + 1) |_| try writer.writeAll(fixture_hash);
    try writer.writeAll("\r\n\r\n");
    try std.testing.expectError(error.TooManyLsdHashes, decode(writer.buffered(), &hashes));
    try std.testing.expectEqualSlices(u8, &@as([20]u8, @splat(0x6a)), &hashes[hashes_max]);
    writer = .fixed(&packet);
    try writer.writeAll(fixture_prefix ++ fixture_hash);
    for (0..headers_max - 3) |_| try writer.writeAll("X: x\r\n");
    try writer.writeAll("\r\n");
    _ = try decode(writer.buffered(), &hashes);
    writer = .fixed(&packet);
    try writer.writeAll(fixture_prefix ++ fixture_hash);
    for (0..headers_max - 2) |_| try writer.writeAll("X: x\r\n");
    try writer.writeAll("\r\n");
    try std.testing.expectError(error.TooManyLsdHeaders, decode(writer.buffered(), &hashes));
}

test "LSD message: encoder rejects invalid bounds and overlap before mutating output" {
    var output: [bytes_max]u8 = @splat(0x6a);
    var value: Announce = .{ .family = .ip4, .port = 1, .info_hashes = &sample_hashes };
    const required = try encoded_length(value);
    try std.testing.expectError(error.BufferTooSmall, encode(value, output[0 .. required - 1]));
    try std.testing.expect(std.mem.allEqual(u8, &output, 0x6a));
    value.cookie = output[0..4];
    try std.testing.expectError(error.OverlappingBuffers, encode(value, &output));
    try std.testing.expect(std.mem.allEqual(u8, &output, 0x6a));
    value.cookie = "bad\r\nvalue";
    try std.testing.expectError(error.InvalidLsdHeader, encode(value, &output));
    value.cookie = " cookie ";
    try std.testing.expectError(error.InvalidLsdCookie, encode(value, &output));
    value.cookie = null;
    value.port = 0;
    try std.testing.expectError(error.InvalidLsdPort, encode(value, &output));
    try std.testing.expect(std.mem.allEqual(u8, &output, 0x6a));
    value.port = 1;
    value.info_hashes = &.{};
    try std.testing.expectError(error.MissingLsdInfoHash, encode(value, &output));
    const too_many: [hashes_max + 1][20]u8 = @splat(@splat(1));
    value.info_hashes = &too_many;
    try std.testing.expectError(error.TooManyLsdHashes, encode(value, &output));
}

test "LSD message: maximum valid announce fits MTU and oversized cookies are rejected" {
    const hashes: [hashes_max][20]u8 = @splat(@splat(0xab));
    const cookie: [cookie_bytes_max]u8 = @splat('a');
    var output: [bytes_max]u8 = undefined;
    var value: Announce = .{
        .family = .ip6,
        .port = 65535,
        .info_hashes = &hashes,
        .cookie = &cookie,
    };
    const packet = try encode(value, &output);
    try std.testing.expect(packet.len <= bytes_max);
    var decoded_hashes: [hashes_max][20]u8 = undefined;
    const decoded = try decode(packet, &decoded_hashes);
    try std.testing.expectEqual(@as(usize, hashes_max), decoded.info_hashes.len);
    try std.testing.expectEqualSlices(u8, &cookie, decoded.cookie.?);
    const oversized: [cookie_bytes_max + 1]u8 = @splat('b');
    value.cookie = &oversized;
    try std.testing.expectError(error.LsdCookieTooLarge, encode(value, &output));
    var writer: std.Io.Writer = .fixed(&output);
    try writer.writeAll(fixture_prefix ++ fixture_hash ++ "Cookie: ");
    try writer.writeAll(&oversized);
    try writer.writeAll("\r\n\r\n");
    const encoded = writer.buffered();
    try std.testing.expectError(error.LsdCookieTooLarge, decode(encoded, &decoded_hashes));
}

test "LSD message: overlapping decoded storage and encoded hashes preserve the packet" {
    var output: [bytes_max]u8 = @splat(0x6a);
    const packet = try encode(.{
        .family = .ip4,
        .port = 1,
        .info_hashes = &sample_hashes,
    }, &output);
    const previous = output;
    const hashes: *[2][20]u8 = @ptrCast(&output);
    try std.testing.expectError(error.OverlappingBuffers, decode(packet, hashes));
    try std.testing.expectEqualSlices(u8, &previous, &output);
    try std.testing.expectError(error.OverlappingBuffers, encode(.{
        .family = .ip4,
        .port = 1,
        .info_hashes = hashes,
    }, &output));
    try std.testing.expectEqualSlices(u8, &previous, &output);
}
