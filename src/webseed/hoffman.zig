const std = @import("std");
const http_url = @import("../tracker/http_url.zig");

pub const url_bytes_max = 4096;
pub const ranges_max = 64;
pub const header_bytes_max = 8192;
pub const retry_digits_max = 10;
pub const retry_sec_default: u32 = 30;
pub const retry_sec_max: u32 = 86400;
pub const backoff_sec_max: u32 = 3600;
pub const failures_before_backoff: u32 = 3;
pub const info_hash_bytes_len = 20;

pub const Range = struct { start_bytes: u32, end_bytes_inclusive: u32 };

pub const Request = struct {
    base_url: []const u8,
    info_hash: [info_hash_bytes_len]u8,
    piece_index: u32,
    piece_length_bytes: u32,
    ranges: []const Range = &.{},
};

pub const Outcome = union(enum) {
    data: []const u8,
    retry_after_sec: u32,
    failure_status: u16,
};

pub const Head = struct {
    status: u16,
    content_length_bytes: ?u64,
    header_bytes: usize,
};

pub fn validate_request(request: Request) !void {
    if (request.base_url.len == 0 or request.base_url.len > http_url.url_bytes_max)
        return error.InvalidUrl;
    _ = http_url.parse(request.base_url) catch return error.InvalidUrl;
    if (std.mem.indexOfScalar(u8, request.base_url, '#') != null) return error.InvalidUrl;
    if (request.piece_length_bytes == 0) return error.InvalidPieceLength;
    if (request.ranges.len > ranges_max) return error.TooManyRanges;
    var next_start_bytes: u64 = 0;
    for (request.ranges) |range| {
        if (range.start_bytes < next_start_bytes or
            range.start_bytes > range.end_bytes_inclusive or
            range.end_bytes_inclusive >= request.piece_length_bytes) return error.InvalidRange;
        next_start_bytes = @as(u64, range.end_bytes_inclusive) + 1;
    }
}

pub fn expected_bytes(request: Request) !u64 {
    try validate_request(request);
    if (request.ranges.len == 0) return request.piece_length_bytes;
    var total_bytes: u64 = 0;
    for (request.ranges) |range| {
        total_bytes += @as(u64, range.end_bytes_inclusive) - range.start_bytes + 1;
    }
    return total_bytes;
}

pub fn encode_url(request: Request, output: []u8) ![]const u8 {
    try validate_request(request);
    var writer: std.Io.Writer = .fixed(output[0..@min(output.len, url_bytes_max)]);
    const base = request.base_url;
    writer.writeAll(base) catch return error.BufferTooSmall;
    const query = std.mem.indexOfScalar(u8, base, '?') != null;
    const open = base[base.len - 1] == '?' or base[base.len - 1] == '&';
    if (!open) writer.writeByte(if (query) '&' else '?') catch return error.BufferTooSmall;
    writer.writeAll("info_hash=") catch return error.BufferTooSmall;
    for (request.info_hash) |byte| write_escaped(&writer, byte) catch
        return error.BufferTooSmall;
    writer.print("&piece={d}", .{request.piece_index}) catch return error.BufferTooSmall;
    for (request.ranges, 0..) |range, index| {
        const prefix = if (index == 0) "&ranges=" else ",";
        writer.print("{s}{d}-{d}", .{ prefix, range.start_bytes, range.end_bytes_inclusive }) catch
            return error.BufferTooSmall;
    }
    return writer.buffered();
}

fn write_escaped(writer: *std.Io.Writer, byte: u8) !void {
    if (std.ascii.isAlphanumeric(byte) or std.mem.indexOfScalar(u8, "-._~", byte) != null)
        return writer.writeByte(byte);
    const hex = "0123456789ABCDEF";
    try writer.writeAll(&.{ '%', hex[byte >> 4], hex[byte & 15] });
}

pub fn parse_head(response: []const u8) !Head {
    const limit = @min(response.len, header_bytes_max);
    const end = std.mem.indexOf(u8, response[0..limit], "\r\n\r\n") orelse {
        if (response.len >= header_bytes_max) return error.HeaderTooLarge;
        return error.TruncatedHeader;
    };
    var lines = std.mem.splitSequence(u8, response[0..end], "\r\n");
    const status_line = lines.next() orelse return error.InvalidResponse;
    const status = try parse_status(status_line);
    var content_length_bytes: ?u64 = null;
    while (lines.next()) |line| {
        try validate_header_line(line);
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse return error.InvalidResponse;
        const name = line[0..colon];
        const value = std.mem.trim(u8, line[colon + 1 ..], " \t");
        if (std.ascii.eqlIgnoreCase(name, "transfer-encoding"))
            return error.TransferEncodingUnsupported;
        if (!std.ascii.eqlIgnoreCase(name, "content-length")) continue;
        if (content_length_bytes != null) return error.InvalidLength;
        content_length_bytes = try parse_decimal(u64, value, 20);
    }
    return .{
        .status = status,
        .content_length_bytes = content_length_bytes,
        .header_bytes = end + 4,
    };
}

fn parse_status(line: []const u8) !u16 {
    if (line.len < 12) return error.InvalidResponse;
    if (!std.mem.startsWith(u8, line, "HTTP/1.1 ") and !std.mem.startsWith(u8, line, "HTTP/1.0 "))
        return error.InvalidResponse;
    if (line.len > 12 and line[12] != ' ') return error.InvalidResponse;
    for (line) |byte| {
        if ((byte < 32 and byte != '\t') or byte == 127) return error.InvalidResponse;
    }
    const status = try parse_decimal(u16, line[9..12], 3);
    if (status < 100) return error.InvalidResponse;
    return status;
}

fn validate_header_line(line: []const u8) !void {
    const colon = std.mem.indexOfScalar(u8, line, ':') orelse return error.InvalidResponse;
    if (colon == 0) return error.InvalidResponse;
    for (line[0..colon]) |byte| {
        if (!std.ascii.isAlphanumeric(byte) and
            std.mem.indexOfScalar(u8, "!#$%&'*+-.^_`|~", byte) == null)
            return error.InvalidResponse;
    }
    for (line) |byte| {
        if ((byte < 32 and byte != '\t') or byte == 127) return error.InvalidResponse;
    }
}

fn parse_decimal(comptime T: type, bytes: []const u8, digits_max: usize) !T {
    if (bytes.len == 0 or bytes.len > digits_max) return error.InvalidNumber;
    for (bytes) |byte| if (!std.ascii.isDigit(byte)) return error.InvalidNumber;
    return std.fmt.parseUnsigned(T, bytes, 10) catch error.InvalidNumber;
}

pub fn parse_retry(body: []const u8) !u32 {
    const trimmed = std.mem.trim(u8, body, " \t\r\n");
    const value = try parse_decimal(u64, trimmed, retry_digits_max);
    return @intCast(@min(value, retry_sec_max));
}

pub fn decode(response: []const u8, request: Request) !Outcome {
    const expected = try expected_bytes(request);
    const head = try parse_head(response);
    const body = response[head.header_bytes..];
    if (head.content_length_bytes) |length| {
        if (body.len < length) return error.TruncatedBody;
        if (body.len > length) return error.ExcessBody;
    }
    return switch (head.status) {
        200 => if (body.len == expected) .{ .data = body } else error.InvalidLength,
        503 => .{ .retry_after_sec = try parse_retry(body) },
        else => .{ .failure_status = head.status },
    };
}

pub const Backoff = struct {
    retry_sec: u32 = retry_sec_default,
    failures: u32 = 0,
    initial_sec: u32 = retry_sec_default,

    pub fn initial(retry_sec: u32) Backoff {
        const bounded = @min(retry_sec, retry_sec_max);
        return .{ .retry_sec = bounded, .initial_sec = bounded };
    }

    pub fn on_success(self: *Backoff) void {
        self.* = .initial(self.initial_sec);
    }

    pub fn on_retry_after(self: *Backoff, retry_after_sec: u32) void {
        self.retry_sec = @min(retry_after_sec, retry_sec_max);
    }

    pub fn on_failure(self: *Backoff) void {
        self.failures +|= 1;
        if (self.failures <= failures_before_backoff) return;
        self.retry_sec = @min(self.retry_sec *| 2, backoff_sec_max);
    }
};

fn test_request(ranges: []const Range) Request {
    return .{
        .base_url = "http://seed.example/seed.php",
        .info_hash = "\x00\x01 ab-._~\xff/?&=%+0123".*,
        .piece_index = 8,
        .piece_length_bytes = 262144,
        .ranges = ranges,
    };
}

test "hoffman: request url escapes the info hash and lists inclusive ranges" {
    const ranges = [_]Range{
        .{ .start_bytes = 49152, .end_bytes_inclusive = 131071 },
        .{ .start_bytes = 180224, .end_bytes_inclusive = 262143 },
    };
    var output: [512]u8 = undefined;
    const url = try encode_url(test_request(&ranges), &output);
    try std.testing.expectEqualStrings(
        "http://seed.example/seed.php?info_hash=%00%01%20ab-._~%FF%2F%3F%26%3D%25%2B0123" ++
            "&piece=8&ranges=49152-131071,180224-262143",
        url,
    );
    const expected = try expected_bytes(test_request(&ranges));
    try std.testing.expectEqual(@as(u64, 81920 + 81920), expected);
    var request = test_request(&.{});
    request.base_url = "https://seed.example/s?token=1";
    const whole = try encode_url(request, &output);
    try std.testing.expect(std.mem.indexOf(u8, whole, "?token=1&info_hash=") != null);
    try std.testing.expect(std.mem.indexOf(u8, whole, "ranges") == null);
    try std.testing.expectEqual(@as(u64, 262144), try expected_bytes(request));
    try std.testing.expectError(error.BufferTooSmall, encode_url(request, output[0..40]));
}

test "hoffman: hostile requests reject overlapping unordered and out of piece ranges" {
    const cases = [_][]const Range{
        &.{.{ .start_bytes = 5, .end_bytes_inclusive = 4 }},
        &.{.{ .start_bytes = 0, .end_bytes_inclusive = 262144 }},
        &.{
            .{ .start_bytes = 0, .end_bytes_inclusive = 10 },
            .{ .start_bytes = 10, .end_bytes_inclusive = 20 },
        },
    };
    var output: [512]u8 = undefined;
    for (cases) |ranges| {
        try std.testing.expectError(error.InvalidRange, encode_url(test_request(ranges), &output));
    }
    var request = test_request(&.{});
    request.base_url = "http://seed.example/a#frag";
    try std.testing.expectError(error.InvalidUrl, encode_url(request, &output));
    request.base_url = "http://seed.example/a?info_hash=1";
    try std.testing.expectError(error.InvalidUrl, encode_url(request, &output));
    request.base_url = "";
    try std.testing.expectError(error.InvalidUrl, encode_url(request, &output));
    request = test_request(&.{});
    request.piece_length_bytes = 0;
    try std.testing.expectError(error.InvalidPieceLength, encode_url(request, &output));
    const many: [ranges_max + 1]Range = @splat(.{ .start_bytes = 0, .end_bytes_inclusive = 0 });
    try std.testing.expectError(error.TooManyRanges, encode_url(test_request(&many), &output));
}

test "hoffman: 200 returns exact borrowed data and 503 returns bounded retry seconds" {
    const ranges = [_]Range{.{ .start_bytes = 0, .end_bytes_inclusive = 3 }};
    const request = test_request(&ranges);
    const ok = "HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\nabcd";
    const data = (try decode(ok, request)).data;
    try std.testing.expectEqualStrings("abcd", data);
    try std.testing.expectEqual(@intFromPtr(ok.ptr) + ok.len - 4, @intFromPtr(data.ptr));
    const busy = try decode("HTTP/1.0 503 Busy\r\n\r\n 120\r\n", request);
    try std.testing.expectEqual(@as(u32, 120), busy.retry_after_sec);
    const huge = try decode("HTTP/1.1 503 Busy\r\n\r\n9999999999", request);
    try std.testing.expectEqual(retry_sec_max, huge.retry_after_sec);
    const missing = try decode("HTTP/1.1 404 Not Found\r\n\r\n", request);
    try std.testing.expectEqual(@as(u16, 404), missing.failure_status);
}

test "hoffman: malformed heads bodies and retry values fail explicitly" {
    const ranges = [_]Range{.{ .start_bytes = 0, .end_bytes_inclusive = 3 }};
    const request = test_request(&ranges);
    const Case = struct { response: []const u8, expected: anyerror };
    for ([_]Case{
        .{ .response = "HTTP/1.1 200 OK\r\n\r\nabc", .expected = error.InvalidLength },
        .{
            .response = "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nabcd",
            .expected = error.TruncatedBody,
        },
        .{
            .response = "HTTP/1.1 200 OK\r\nContent-Length: 3\r\n\r\nabcd",
            .expected = error.ExcessBody,
        },
        .{ .response = "HTTP/1.1 503 x\r\n\r\nsoon", .expected = error.InvalidNumber },
        .{ .response = "HTTP/1.1 503 x\r\n\r\n", .expected = error.InvalidNumber },
        .{ .response = "HTTP/1.1 503 x\r\n\r\n-1", .expected = error.InvalidNumber },
        .{ .response = "HTTP/2 200 OK\r\n\r\n", .expected = error.InvalidResponse },
        .{ .response = "HTTP/1.1 2x0 OK\r\n\r\n", .expected = error.InvalidNumber },
        .{
            .response = "HTTP/1.1 200 OK\r\nBad Header: 1\r\n\r\n",
            .expected = error.InvalidResponse,
        },
        .{
            .response = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n",
            .expected = error.TransferEncodingUnsupported,
        },
        .{
            .response = "HTTP/1.1 200 OK\r\nContent-Length: 4\r\nContent-Length: 4\r\n\r\nabcd",
            .expected = error.InvalidLength,
        },
        .{ .response = "HTTP/1.1 200 OK\r\n", .expected = error.TruncatedHeader },
    }) |case| {
        try std.testing.expectError(case.expected, decode(case.response, request));
    }
    const oversized: [header_bytes_max]u8 = @splat('a');
    try std.testing.expectError(error.HeaderTooLarge, parse_head(&oversized));
}

test "hoffman: backoff starts at thirty seconds honors 503 and grows after three failures" {
    var backoff: Backoff = .{};
    try std.testing.expectEqual(retry_sec_default, backoff.retry_sec);
    for (0..failures_before_backoff) |_| backoff.on_failure();
    try std.testing.expectEqual(retry_sec_default, backoff.retry_sec);
    backoff.on_failure();
    try std.testing.expectEqual(retry_sec_default * 2, backoff.retry_sec);
    for (0..32) |_| backoff.on_failure();
    try std.testing.expectEqual(backoff_sec_max, backoff.retry_sec);
    backoff.on_retry_after(7);
    try std.testing.expectEqual(@as(u32, 7), backoff.retry_sec);
    backoff.on_success();
    try std.testing.expectEqual(@as(u32, 0), backoff.failures);
}

test "hoffman: fuzzed responses never return data of unexpected length" {
    try std.testing.fuzz({}, fuzz_decode, .{});
}

fn fuzz_decode(_: void, smith: *std.testing.Smith) !void {
    var bytes: [256]u8 = undefined;
    const template = "HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\nabcd";
    @memcpy(bytes[0..template.len], template);
    var length = template.len;
    if (smith.value(bool)) bytes[smith.index(template.len)] = smith.value(u8);
    if (smith.value(bool)) length = smith.index(template.len + 1);
    const ranges = [_]Range{.{ .start_bytes = 0, .end_bytes_inclusive = 3 }};
    const outcome = decode(bytes[0..length], test_request(&ranges)) catch return;
    switch (outcome) {
        .data => |data| try std.testing.expectEqual(@as(usize, 4), data.len),
        .retry_after_sec => |seconds| try std.testing.expect(seconds <= retry_sec_max),
        .failure_status => |status| try std.testing.expect(status >= 100),
    }
}
