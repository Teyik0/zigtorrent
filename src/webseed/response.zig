const std = @import("std");

pub const Range = struct { start: u64, length: u32, total: u64 };
pub const single_request_bytes_max = 16384;

pub const Stream = struct {
    header: [8192]u8 = undefined,
    header_len: usize = 0,
    received: u64 = 0,
    headers_done: bool = false,
    range: Range,

    pub fn init(range: Range) !Stream {
        if (range.length == 0 or range.start >= range.total or
            range.length > range.total - range.start) return error.InvalidRange;
        return .{ .range = range };
    }

    pub fn feed(self: *Stream, bytes: []const u8, sink: anytype) !void {
        var offset: usize = 0;
        while (!self.headers_done and offset < bytes.len) : (offset += 1) {
            if (self.header_len == self.header.len) return error.HeaderTooLarge;
            self.header[self.header_len] = bytes[offset];
            self.header_len += 1;
            const header = self.header[0..self.header_len];
            if (std.mem.endsWith(u8, header, "\r\n\r\n")) {
                try validate(header, self.range);
                self.headers_done = true;
            }
        }
        const body = bytes[offset..];
        if (body.len == 0) return;
        if (body.len > self.range.length - self.received) return error.ExcessBody;
        try sink.write(body);
        self.received += body.len;
    }

    pub fn complete(self: *const Stream) bool {
        return self.received == self.range.length;
    }

    pub fn finish(self: *const Stream) !void {
        if (!self.headers_done or !self.complete()) return error.TruncatedBody;
    }
};

pub const Decoder = struct {
    stream: Stream,
    output: []u8,
    received: usize = 0,

    pub fn init(range: Range, output: []u8) !Decoder {
        if (range.length > single_request_bytes_max or output.len != range.length)
            return error.InvalidRange;
        return .{ .stream = try .init(range), .output = output };
    }

    pub fn feed(self: *Decoder, bytes: []const u8) !void {
        return self.stream.feed(bytes, self);
    }

    pub fn write(self: *Decoder, bytes: []const u8) !void {
        if (bytes.len > self.output.len - self.received) return error.ExcessBody;
        @memcpy(self.output[self.received..][0..bytes.len], bytes);
        self.received += bytes.len;
    }

    pub fn finish(self: *const Decoder) !void {
        return self.stream.finish();
    }
};

pub fn validate(header: []const u8, range: Range) !void {
    if (range.length == 0 or range.start >= range.total or
        range.length > range.total - range.start) return error.InvalidRange;
    var lines = std.mem.splitSequence(u8, header, "\r\n");
    const status = lines.next() orelse return error.InvalidResponse;
    if (status.len < 13 or status[12] != ' ' or
        (!std.mem.startsWith(u8, status, "HTTP/1.1 ") and
            !std.mem.startsWith(u8, status, "HTTP/1.0 "))) return error.InvalidResponse;
    if (status[9] == '3') return error.RedirectRejected;
    if (!std.mem.eql(u8, status[9..12], "206")) return error.StatusRejected;
    for (status[13..]) |byte| {
        if ((byte < 32 and byte != '\t') or byte == 127) return error.InvalidResponse;
    }
    var length_seen = false;
    var range_seen = false;
    while (lines.next()) |line| {
        if (line.len == 0) break;
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse return error.InvalidResponse;
        if (colon == 0) return error.InvalidResponse;
        for (line) |byte| {
            if ((byte < 32 and byte != '\t') or byte == 127) return error.InvalidResponse;
        }
        const name = line[0..colon];
        for (name) |byte| {
            if (!std.ascii.isAlphanumeric(byte) and
                std.mem.indexOfScalar(u8, "!#$%&'*+-.^_`|~", byte) == null)
                return error.InvalidResponse;
        }
        const value = std.mem.trim(u8, line[colon + 1 ..], " \t");
        if (std.ascii.eqlIgnoreCase(name, "content-length")) {
            if (length_seen or try decimal(value) != range.length) return error.InvalidLength;
            length_seen = true;
        } else if (std.ascii.eqlIgnoreCase(name, "content-range")) {
            if (range_seen) return error.InvalidRange;
            try content_range(value, range);
            range_seen = true;
        } else if (std.ascii.eqlIgnoreCase(name, "transfer-encoding")) {
            return error.TransferEncodingUnsupported;
        } else if (std.ascii.eqlIgnoreCase(name, "content-encoding")) {
            if (!std.ascii.eqlIgnoreCase(value, "identity")) return error.EncodingUnsupported;
        }
    }
    if (!length_seen or !range_seen) return error.MissingRangeHeaders;
}

fn decimal(bytes: []const u8) !u64 {
    if (bytes.len == 0) return error.InvalidResponse;
    for (bytes) |byte| if (!std.ascii.isDigit(byte)) return error.InvalidResponse;
    return std.fmt.parseInt(u64, bytes, 10) catch error.InvalidResponse;
}

fn content_range(value: []const u8, expected: Range) !void {
    if (!std.mem.startsWith(u8, value, "bytes ")) return error.InvalidRange;
    const dash = std.mem.indexOfScalar(u8, value, '-') orelse return error.InvalidRange;
    const slash = std.mem.indexOfScalar(u8, value, '/') orelse return error.InvalidRange;
    if (dash < 6 or slash <= dash) return error.InvalidRange;
    if (try decimal(value[6..dash]) != expected.start or
        try decimal(value[dash + 1 .. slash]) != expected.start + expected.length - 1 or
        try decimal(value[slash + 1 ..]) != expected.total) return error.InvalidRange;
}

test "range decoder rejects status redirects truncation excess and shifted ranges" {
    var bytes: [3]u8 = undefined;
    const range: Range = .{ .start = 2, .length = 3, .total = 8 };
    var decoder = try Decoder.init(range, &bytes);
    const header = "HTTP/1.1 206 Partial Content\r\nContent-Length: 3\r\n" ++
        "Content-Range: bytes 2-4/8\r\n\r\n";
    for (header) |byte| try decoder.feed(&.{byte});
    try decoder.feed("ab");
    try std.testing.expectError(error.TruncatedBody, decoder.finish());
    try decoder.feed("c");
    try decoder.finish();
    try std.testing.expectEqualStrings("abc", &bytes);
    try std.testing.expectError(error.ExcessBody, decoder.feed("x"));
    try std.testing.expectError(error.RedirectRejected, validate("HTTP/1.1 302 Found\r\n", range));
    try std.testing.expectError(error.StatusRejected, validate("HTTP/1.1 200 OK\r\n", range));
    try std.testing.expectError(error.InvalidRange, content_range("bytes 1-3/8", range));
}

test "webseed headers reject duplicate framing encoding overflow and missing range" {
    const range: Range = .{ .start = 0, .length = 3, .total = 3 };
    const prefix = "HTTP/1.1 206 Partial Content\r\nContent-Range: bytes 0-2/3\r\n";
    try std.testing.expectError(error.InvalidLength, validate(prefix ++
        "Content-Length: 3\r\nContent-Length: 3\r\n\r\n", range));
    try std.testing.expectError(error.TransferEncodingUnsupported, validate(prefix ++
        "Content-Length: 3\r\nTransfer-Encoding: chunked\r\n\r\n", range));
    try std.testing.expectError(error.EncodingUnsupported, validate(prefix ++
        "Content-Length: 3\r\nContent-Encoding: gzip\r\n\r\n", range));
    try std.testing.expectError(error.InvalidResponse, validate(prefix ++
        "Content-Length: 18446744073709551616\r\n\r\n", range));
    try std.testing.expectError(
        error.MissingRangeHeaders,
        validate("HTTP/1.1 206 Partial Content\r\nContent-Length: 3\r\n\r\n", range),
    );
    try std.testing.expectError(error.InvalidResponse, content_range("bytes 0-2/*", range));
}

test "webseed HTTP status controls reject and extension field token characters accept" {
    const range: Range = .{ .start = 0, .length = 3, .total = 3 };
    const framing = "\r\nContent-Length: 3\r\nContent-Range: bytes 0-2/3\r\n\r\n";
    try std.testing.expectError(error.InvalidResponse, validate("HTTP/1.1 206 OK\nInjected" ++ framing, range));
    try validate("HTTP/1.1 206 OK\r\nX_Origin: local" ++ framing, range);
}

const CountingSink = struct {
    bytes: u64 = 0,
    writes: u32 = 0,

    pub fn write(self: *CountingSink, bytes: []const u8) !void {
        self.bytes += bytes.len;
        self.writes += 1;
    }
};

test "webseed range stream forwards bodies larger than one block without buffering" {
    const length: u32 = 3 * single_request_bytes_max + 5;
    const range: Range = .{ .start = 7, .length = length, .total = length + 10 };
    var stream = try Stream.init(range);
    var sink: CountingSink = .{};
    var header_bytes: [160]u8 = undefined;
    const header = try std.fmt.bufPrint(&header_bytes, "HTTP/1.1 206 Partial Content\r\n" ++
        "Content-Length: {d}\r\nContent-Range: bytes 7-{d}/{d}\r\n\r\nab", .{
        length, 7 + length - 1, length + 10,
    });
    try stream.feed(header, &sink);
    try std.testing.expectEqual(@as(u64, 2), sink.bytes);
    const chunk: [4096]u8 = @splat('z');
    while (sink.bytes + chunk.len <= length) try stream.feed(&chunk, &sink);
    try std.testing.expectError(error.TruncatedBody, stream.finish());
    const remaining: usize = @intCast(length - sink.bytes);
    try std.testing.expectError(error.ExcessBody, stream.feed(chunk[0 .. remaining + 1], &sink));
    try stream.feed(chunk[0..remaining], &sink);
    try stream.finish();
    try std.testing.expectEqual(@as(u64, length), sink.bytes);
    try std.testing.expectError(error.InvalidRange, Decoder.init(range, &.{}));
}
