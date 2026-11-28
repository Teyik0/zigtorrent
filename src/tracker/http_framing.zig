const std = @import("std");
const in_place = @import("../io/in_place.zig");
const http_encoding = @import("http_encoding.zig");

pub const header_bytes_max = 8192;
pub const body_bytes_max = 65536;
pub const wire_bytes_max = 1024 * 1024;
const line_bytes_max = 1024;
const State = enum { headers, fixed, eof, size, data, data_cr, data_lf, trailers, done };

pub const Decoder = struct {
    header: [header_bytes_max]u8 = undefined,
    body: [body_bytes_max]u8 = undefined,
    line: [line_bytes_max]u8 = undefined,
    wire_len: usize = 0,
    header_len: usize = 0,
    body_len: usize = 0,
    line_len: usize = 0,
    remaining: usize = 0,
    trailer_bytes: usize = 0,
    state: State = .headers,
    content_encoding_allowed: bool = false,
    content_encoding: http_encoding.Encoding = .identity,
    body_bytes_limit: usize = body_bytes_max,

    pub fn feed(self: *Decoder, bytes: []const u8) !void {
        if (bytes.len > wire_bytes_max - self.wire_len) return error.HttpResponseTooLarge;
        self.wire_len += bytes.len;
        for (bytes) |byte| switch (self.state) {
            .headers => try self.header_byte(byte),
            .fixed => {
                try self.body_byte(byte);
                self.remaining -= 1;
                if (self.remaining == 0) self.state = .done;
            },
            .eof => try self.body_byte(byte),
            .size, .trailers => try self.line_byte(byte),
            .data => {
                try self.body_byte(byte);
                self.remaining -= 1;
                if (self.remaining == 0) self.state = .data_cr;
            },
            .data_cr => {
                if (byte != '\r') return error.HttpInvalidResponse;
                self.state = .data_lf;
            },
            .data_lf => {
                if (byte != '\n') return error.HttpInvalidResponse;
                self.state = .size;
            },
            .done => return error.HttpInvalidResponse,
        };
    }

    pub fn finished(self: *const Decoder) bool {
        return self.state == .done;
    }

    pub fn finish(self: *Decoder) ![]const u8 {
        if (self.state == .eof) self.state = .done;
        if (self.state != .done) return error.HttpTruncatedResponse;
        return self.body[0..self.body_len];
    }

    fn body_byte(self: *Decoder, byte: u8) !void {
        if (self.body_len >= @min(self.body.len, self.body_bytes_limit))
            return error.HttpBodyTooLarge;
        self.body[self.body_len] = byte;
        self.body_len += 1;
    }

    fn header_byte(self: *Decoder, byte: u8) !void {
        if (self.header_len == self.header.len) return error.HttpHeaderTooLarge;
        self.header[self.header_len] = byte;
        self.header_len += 1;
        const source = self.header[0..self.header_len];
        if (!std.mem.endsWith(u8, source, "\r\n\r\n")) return;
        const fields = try parse_headers(source);
        if (fields.encoding != .identity and !self.content_encoding_allowed) {
            return error.HttpContentEncodingUnsupported;
        }
        self.content_encoding = fields.encoding;
        if (fields.chunked) {
            self.state = .size;
        } else if (fields.length) |length| {
            if (length > self.body_bytes_limit) return error.HttpBodyTooLarge;
            self.remaining = length;
            self.state = if (length == 0) .done else .fixed;
        } else self.state = .eof;
    }

    fn line_byte(self: *Decoder, byte: u8) !void {
        if (self.state == .trailers) {
            self.trailer_bytes += 1;
            if (self.trailer_bytes > header_bytes_max) return error.HttpHeaderTooLarge;
        }
        if (self.line_len == self.line.len) return error.HttpHeaderTooLarge;
        self.line[self.line_len] = byte;
        self.line_len += 1;
        if (byte != '\n') return;
        if (self.line_len < 2 or self.line[self.line_len - 2] != '\r') {
            return error.HttpInvalidResponse;
        }
        const line = self.line[0 .. self.line_len - 2];
        if (self.state == .size) {
            self.remaining = try chunk_size(line);
            const limit = @min(body_bytes_max, self.body_bytes_limit);
            if (self.remaining > limit -| self.body_len) return error.HttpBodyTooLarge;
            self.state = if (self.remaining == 0) .trailers else .data;
        } else if (line.len == 0) {
            self.state = .done;
        } else {
            const field = try parse_field(line);
            if (std.ascii.eqlIgnoreCase(field.name, "content-length") or
                std.ascii.eqlIgnoreCase(field.name, "transfer-encoding"))
            {
                return error.HttpInvalidResponse;
            }
        }
        self.line_len = 0;
    }
};

const Fields = struct {
    length: ?usize = null,
    chunked: bool = false,
    encoding: http_encoding.Encoding = .identity,
    encoding_seen: bool = false,
};
const Field = struct { name: []const u8, value: []const u8 };

fn parse_headers(source: []const u8) !Fields {
    var lines = std.mem.splitSequence(u8, source, "\r\n");
    const status = lines.next() orelse return error.HttpInvalidResponse;
    try validate_status(status);
    var fields: Fields = .{};
    var count: usize = 0;
    while (lines.next()) |line| {
        if (line.len == 0) break;
        count += 1;
        if (count > 128) return error.HttpHeaderTooLarge;
        const field = try parse_field(line);
        if (std.ascii.eqlIgnoreCase(field.name, "content-length")) {
            if (fields.length != null) return error.HttpInvalidResponse;
            if (field.value.len == 0) return error.HttpInvalidResponse;
            for (field.value) |byte| {
                if (!std.ascii.isDigit(byte)) return error.HttpInvalidResponse;
            }
            const length = std.fmt.parseInt(usize, field.value, 10) catch
                return error.HttpInvalidResponse;
            if (length > body_bytes_max) return error.HttpBodyTooLarge;
            fields.length = length;
        } else if (std.ascii.eqlIgnoreCase(field.name, "transfer-encoding")) {
            if (fields.chunked or !std.ascii.eqlIgnoreCase(field.value, "chunked")) {
                return error.HttpInvalidResponse;
            }
            fields.chunked = true;
        } else if (std.ascii.eqlIgnoreCase(field.name, "content-encoding")) {
            if (fields.encoding_seen) return error.HttpContentEncodingUnsupported;
            fields.encoding_seen = true;
            fields.encoding = http_encoding.from_header(field.value) orelse
                return error.HttpContentEncodingUnsupported;
        }
    }
    if (fields.chunked and fields.length != null) return error.HttpInvalidResponse;
    return fields;
}

fn validate_status(source: []const u8) !void {
    if (source.len < 13 or (!std.mem.startsWith(u8, source, "HTTP/1.1 ") and
        !std.mem.startsWith(u8, source, "HTTP/1.0 ")) or source[12] != ' ')
    {
        return error.HttpInvalidResponse;
    }
    for (source[9..12]) |byte| if (!std.ascii.isDigit(byte)) return error.HttpInvalidResponse;
    for (source[13..]) |byte| {
        if ((byte < 32 and byte != '\t') or byte == 127) return error.HttpInvalidResponse;
    }
    if (!std.mem.eql(u8, source[9..12], "200")) return error.HttpStatusRejected;
}

fn parse_field(source: []const u8) !Field {
    const colon = std.mem.indexOfScalar(u8, source, ':') orelse return error.HttpInvalidResponse;
    if (colon == 0) return error.HttpInvalidResponse;
    for (source[0..colon]) |byte| {
        if (!std.ascii.isAlphanumeric(byte) and
            std.mem.indexOfScalar(u8, "!#$%&'*+-.^_`|~", byte) == null)
        {
            return error.HttpInvalidResponse;
        }
    }
    const value = std.mem.trim(u8, source[colon + 1 ..], " \t");
    for (value) |byte| {
        if ((byte < 32 and byte != '\t') or byte == 127) return error.HttpInvalidResponse;
    }
    return .{ .name = source[0..colon], .value = value };
}

fn chunk_size(source: []const u8) !usize {
    const end = std.mem.indexOfScalar(u8, source, ';') orelse source.len;
    const number = std.mem.trimEnd(u8, source[0..end], " \t");
    if (number.len == 0 or (end == source.len and number.len != source.len)) {
        return error.HttpInvalidResponse;
    }
    for (number) |byte| {
        _ = std.fmt.charToDigit(byte, 16) catch return error.HttpInvalidResponse;
    }
    try validate_extensions(source[end..]);
    return std.fmt.parseInt(usize, number, 16) catch error.HttpInvalidResponse;
}

fn token(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or
        std.mem.indexOfScalar(u8, "!#$%&'*+-.^_`|~", byte) != null;
}

fn validate_extensions(source: []const u8) !void {
    var index: usize = 0;
    while (index < source.len) {
        if (source[index] != ';') return error.HttpInvalidResponse;
        index += 1;
        skip_spaces(source, &index);
        const name = index;
        while (index < source.len and token(source[index])) index += 1;
        if (index == name) return error.HttpInvalidResponse;
        skip_spaces(source, &index);
        if (index < source.len and source[index] == '=') {
            index += 1;
            skip_spaces(source, &index);
            if (index < source.len and source[index] == '"') {
                index = try quoted_end(source, index + 1);
            } else {
                const value = index;
                while (index < source.len and token(source[index])) index += 1;
                if (index == value) return error.HttpInvalidResponse;
            }
        }
        skip_spaces(source, &index);
    }
}

fn skip_spaces(source: []const u8, index: *usize) void {
    while (index.* < source.len and (source[index.*] == ' ' or source[index.*] == '\t')) {
        index.* += 1;
    }
}

fn quoted_end(source: []const u8, first: usize) !usize {
    var index = first;
    while (index < source.len) : (index += 1) {
        const byte = source[index];
        if (byte == '"') return index + 1;
        if (byte == '\\') {
            index += 1;
            if (index == source.len) return error.HttpInvalidResponse;
        }
        if ((source[index] < 32 and source[index] != '\t') or source[index] == 127) {
            return error.HttpInvalidResponse;
        }
    }
    return error.HttpInvalidResponse;
}

test "HTTP framing: fragmented fixed chunked and close-delimited bodies" {
    const fixtures = [_][]const u8{
        "HTTP/1.1 200 OK\r\nContent-Length: 3\r\n\r\nabc",
        "HTTP/1.0 200 OK\r\n\r\nabc",
        "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n" ++
            "1\r\na\r\n2;x=y\r\nbc\r\n0\r\nX-A: b\r\n\r\n",
    };
    const decoder = try std.testing.allocator.create(Decoder);
    defer std.testing.allocator.destroy(decoder);
    for (fixtures) |source| {
        in_place.assign_defaults(@TypeOf(decoder.*), decoder);
        for (source) |byte| try decoder.feed(&.{byte});
        try std.testing.expectEqualStrings("abc", try decoder.finish());
    }
}

test "HTTP framing: hostile framing and saturation are explicit" {
    const fixtures = [_][]const u8{
        "HTTP/1.1 302 Found\r\n\r\n",
        "HTTP/1.1 200 OK\r\nContent-Length: 0\r\nContent-Length: 0\r\n\r\n",
        "HTTP/1.1 200 OK\r\nContent-Length: 3\r\nTransfer-Encoding: chunked\r\n\r\n",
        "HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\n\r\n",
        "HTTP/1.1 200 OK\r\nContent-Length: 65537\r\n\r\n",
        "HTTP/1.1 200 OK\r\n X: y\r\n\r\n",
        "HTTP/1.1 200 OK\r\nX : y\r\n\r\n",
        "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n2\n",
        "HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\nx",
    };
    const decoder = try std.testing.allocator.create(Decoder);
    defer std.testing.allocator.destroy(decoder);
    for (fixtures) |source| {
        in_place.assign_defaults(@TypeOf(decoder.*), decoder);
        if (decoder.feed(source)) |_| return error.TestUnexpectedResult else |_| {}
    }
    in_place.assign_defaults(@TypeOf(decoder.*), decoder);
    try decoder.feed("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nx");
    try std.testing.expectError(error.HttpTruncatedResponse, decoder.finish());
}

test "HTTP framing: content encoding is opt-in and records one supported coding" {
    const decoder = try std.testing.allocator.create(Decoder);
    defer std.testing.allocator.destroy(decoder);
    for ([_][]const u8{ "gzip", "x-gzip", "deflate" }) |name| {
        var bytes: [128]u8 = undefined;
        const source = try std.fmt.bufPrint(
            &bytes,
            "HTTP/1.1 200 OK\r\nContent-Encoding: {s}\r\nContent-Length: 1\r\n\r\nz",
            .{name},
        );
        in_place.assign_defaults(@TypeOf(decoder.*), decoder);
        try std.testing.expectError(error.HttpContentEncodingUnsupported, decoder.feed(source));
        in_place.assign_defaults(@TypeOf(decoder.*), decoder);
        decoder.content_encoding_allowed = true;
        try decoder.feed(source);
        try std.testing.expectEqualStrings("z", try decoder.finish());
        try std.testing.expect(decoder.content_encoding != .identity);
    }
    for ([_][]const u8{
        "HTTP/1.1 200 OK\r\nContent-Encoding: br\r\n\r\n",
        "HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\nContent-Encoding: gzip\r\n\r\n",
        "HTTP/1.1 200 OK\r\nContent-Encoding: gzip, deflate\r\n\r\n",
    }) |source| {
        in_place.assign_defaults(@TypeOf(decoder.*), decoder);
        decoder.content_encoding_allowed = true;
        try std.testing.expectError(error.HttpContentEncodingUnsupported, decoder.feed(source));
    }
    in_place.assign_defaults(@TypeOf(decoder.*), decoder);
    decoder.content_encoding_allowed = true;
    try decoder.feed("HTTP/1.1 200 OK\r\nContent-Encoding: identity\r\nContent-Length: 0\r\n\r\n");
    try std.testing.expectEqual(http_encoding.Encoding.identity, decoder.content_encoding);
}

test "HTTP framing: every truncated fixed and chunked prefix rejects completion" {
    const decoder = try std.testing.allocator.create(Decoder);
    defer std.testing.allocator.destroy(decoder);
    const fixtures = [_][]const u8{
        "HTTP/1.1 200 OK\r\nContent-Length: 3\r\n\r\nabc",
        "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3;x=\"a\\\"b\"\r\nabc\r\n0\r\n\r\n",
    };
    for (fixtures) |source| {
        for (0..source.len) |length| {
            in_place.assign_defaults(@TypeOf(decoder.*), decoder);
            try decoder.feed(source[0..length]);
            try std.testing.expectError(error.HttpTruncatedResponse, decoder.finish());
        }
        in_place.assign_defaults(@TypeOf(decoder.*), decoder);
        try decoder.feed(source);
        try std.testing.expectEqualStrings("abc", try decoder.finish());
    }
    for ([_][]const u8{ "1;", "1;x=", "1;x=\"abc", "1;;x=y", "1;x=\"a\x01\"" }) |size| {
        if (chunk_size(size)) |_| return error.TestUnexpectedResult else |_| {}
    }
}

test "HTTP framing: bounded hostile framing fuzz never exceeds buffers" {
    try std.testing.fuzz({}, fuzz_framing, .{});
}

fn fuzz_framing(_: void, smith: *std.testing.Smith) !void {
    const decoder = try std.testing.allocator.create(Decoder);
    defer std.testing.allocator.destroy(decoder);
    in_place.assign_defaults(@TypeOf(decoder.*), decoder);
    var bytes: [512]u8 = undefined;
    const length = smith.index(bytes.len + 1);
    for (bytes[0..length]) |*byte| byte.* = smith.value(u8);
    switch (smith.index(3)) {
        0 => try decoder.feed("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n"),
        1 => {
            var header: [128]u8 = undefined;
            const source = try std.fmt.bufPrint(
                &header,
                "HTTP/1.1 200 OK\r\nContent-Length: {d}\r\n\r\n",
                .{length},
            );
            try decoder.feed(source);
        },
        else => {},
    }
    decoder.feed(bytes[0..length]) catch return;
    if (decoder.finish()) |body| {
        try std.testing.expect(body.len <= body_bytes_max);
    } else |_| {}
    try std.testing.expect(decoder.header_len <= header_bytes_max);
    try std.testing.expect(decoder.body_len <= body_bytes_max);
    try std.testing.expect(decoder.line_len <= line_bytes_max);
    try std.testing.expect(decoder.wire_len <= wire_bytes_max);
}

test "HTTP framing: wire budget bounds long extensions before decoded body fills" {
    const decoder = try std.testing.allocator.create(Decoder);
    defer std.testing.allocator.destroy(decoder);
    in_place.assign_defaults(@TypeOf(decoder.*), decoder);
    try decoder.feed("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n");
    var chunk: [1000]u8 = @splat('x');
    @memcpy(chunk[0..4], "1;a=");
    @memcpy(chunk[995..], "\r\na\r\n");
    while (decoder.wire_len + chunk.len <= wire_bytes_max) try decoder.feed(&chunk);
    const before = decoder.wire_len;
    try std.testing.expectError(error.HttpResponseTooLarge, decoder.feed(&chunk));
    try std.testing.expectEqual(before, decoder.wire_len);
    try std.testing.expect(decoder.body_len < 2048);
}

test "HTTP framing: header count byte capacity and EOF body capacity reject explicitly" {
    const decoder = try std.testing.allocator.create(Decoder);
    defer std.testing.allocator.destroy(decoder);
    in_place.assign_defaults(@TypeOf(decoder.*), decoder);
    try decoder.feed("HTTP/1.1 200 OK\r\n");
    for (0..129) |_| try decoder.feed("X: y\r\n");
    try std.testing.expectError(error.HttpHeaderTooLarge, decoder.feed("\r\n"));
    in_place.assign_defaults(@TypeOf(decoder.*), decoder);
    const full_header: [header_bytes_max]u8 = @splat('x');
    try decoder.feed(&full_header);
    try std.testing.expectError(error.HttpHeaderTooLarge, decoder.feed("x"));
    in_place.assign_defaults(@TypeOf(decoder.*), decoder);
    try decoder.feed("HTTP/1.0 200 OK\r\n\r\n");
    const full_body: [body_bytes_max]u8 = @splat('b');
    try decoder.feed(&full_body);
    try std.testing.expectError(error.HttpBodyTooLarge, decoder.feed("b"));
}
