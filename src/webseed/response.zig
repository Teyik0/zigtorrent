const std = @import("std");

pub const Range = struct { start: u64, length: u32, total: u64 };
pub const Decoder = struct {
    header: [8192]u8 = undefined,
    header_len: usize = 0,
    received: usize = 0,
    headers_done: bool = false,
    range: Range,
    output: []u8,

    pub fn init(range: Range, output: []u8) !Decoder {
        if (range.length == 0 or range.length > 16384 or output.len != range.length or
            range.start >= range.total or range.length > range.total - range.start)
            return error.InvalidRange;
        return .{ .range = range, .output = output };
    }

    pub fn feed(self: *Decoder, bytes: []const u8) !void {
        for (bytes) |byte| {
            if (!self.headers_done) {
                if (self.header_len == self.header.len) return error.HeaderTooLarge;
                self.header[self.header_len] = byte;
                self.header_len += 1;
                const header = self.header[0..self.header_len];
                if (std.mem.endsWith(u8, header, "\r\n\r\n")) {
                    try validate(header, self.range);
                    self.headers_done = true;
                }
            } else {
                if (self.received == self.output.len) return error.ExcessBody;
                self.output[self.received] = byte;
                self.received += 1;
            }
        }
    }

    pub fn finish(self: Decoder) !void {
        if (!self.headers_done or self.received != self.output.len) return error.TruncatedBody;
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
