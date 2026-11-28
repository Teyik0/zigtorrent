const std = @import("std");
const chain = @import("chain.zig");

pub const certificates_max = 64;
pub const certificate_bytes_max = 16384;
pub const decoded_bytes_max = certificates_max * certificate_bytes_max;
pub const source_bytes_max = 2 * 1024 * 1024;
pub const Options = struct { source: []const u8, output: []u8, spans: []chain.Span };
pub const Error = error{
    InputTooLarge,
    EmptyPem,
    EmptyCertificate,
    UnsupportedPemLabel,
    InvalidPem,
    TruncatedPem,
    TrailingPemData,
    InvalidBase64Character,
    InvalidBase64Padding,
    CertificateTooLarge,
    TooManyCertificates,
    BufferTooSmall,
    BufferOverlap,
};
const begin_marker = "-----BEGIN CERTIFICATE-----";
const end_marker = "-----END CERTIFICATE-----";

pub fn decode(options: Options) Error!chain.Certificates {
    if (options.source.len > source_bytes_max) return error.InputTooLarge;
    const spans = options.spans[0..@min(options.spans.len, certificates_max)];
    const span_bytes = std.mem.sliceAsBytes(spans);
    if (overlap(options.source, options.output) or overlap(options.source, span_bytes) or
        overlap(options.output, span_bytes)) return error.BufferOverlap;
    var decoder: Decoder = .{ .options = options };
    errdefer decoder.invalidate();
    while (true) {
        decoder.skip_space();
        if (decoder.position == options.source.len) break;
        try decoder.marker(begin_marker, true);
        if (decoder.count == certificates_max) return error.TooManyCertificates;
        if (decoder.count == options.spans.len) return error.BufferTooSmall;
        const start = decoder.written;
        try decoder.certificate();
        options.spans[decoder.count] = .{
            .start = @intCast(start),
            .end = @intCast(decoder.written),
        };
        decoder.count += 1;
    }
    if (decoder.count == 0) return error.EmptyPem;
    return .{ .bytes = options.output[0..decoder.written], .spans = spans[0..decoder.count] };
}

const Decoder = struct {
    options: Options,
    position: usize = 0,
    written: usize = 0,
    count: usize = 0,

    fn skip_space(self: *Decoder) void {
        while (self.position < self.options.source.len and
            is_space(self.options.source[self.position])) self.position += 1;
    }

    fn marker(self: *Decoder, expected: []const u8, beginning: bool) Error!void {
        const remaining = self.options.source[self.position..];
        const compared = @min(remaining.len, expected.len);
        if (std.mem.eql(u8, remaining[0..compared], expected[0..compared])) {
            if (remaining.len < expected.len) return error.TruncatedPem;
            self.position += expected.len;
            return;
        }
        if (std.mem.startsWith(u8, remaining, "-----BEGIN ") or
            std.mem.startsWith(u8, remaining, "-----END ")) return error.UnsupportedPemLabel;
        if (beginning and self.count != 0) return error.TrailingPemData;
        return error.InvalidPem;
    }

    fn certificate(self: *Decoder) Error!void {
        const start = self.written;
        var quartet: [4]u8 = undefined;
        var length: usize = 0;
        var padded = false;
        while (true) {
            self.skip_space();
            if (self.position == self.options.source.len) return error.TruncatedPem;
            const byte = self.options.source[self.position];
            if (byte == '-') {
                try self.marker(end_marker, false);
                if (length != 0) return error.InvalidBase64Padding;
                if (self.written == start) return error.EmptyCertificate;
                return;
            }
            if (padded) return error.InvalidBase64Padding;
            if (byte != '=') _ = try sextet(byte);
            quartet[length] = byte;
            length += 1;
            self.position += 1;
            if (length == quartet.len) {
                const chunk = try decode_quartet(quartet);
                if (self.written - start + chunk.length > certificate_bytes_max)
                    return error.CertificateTooLarge;
                if (chunk.length > self.options.output.len - self.written)
                    return error.BufferTooSmall;
                @memcpy(
                    self.options.output[self.written..][0..chunk.length],
                    chunk.bytes[0..chunk.length],
                );
                self.written += chunk.length;
                padded = chunk.length != 3;
                length = 0;
            }
        }
    }

    fn invalidate(self: *Decoder) void {
        @memset(self.options.output[0..self.written], 0);
        @memset(self.options.spans[0..self.count], .{ .start = 0, .end = 0 });
    }
};

const DecodedQuartet = struct { bytes: [3]u8, length: u2 };

fn decode_quartet(source: [4]u8) Error!DecodedQuartet {
    if (source[0] == '=' or source[1] == '=') return error.InvalidBase64Padding;
    const first = try sextet(source[0]);
    const second = try sextet(source[1]);
    var result: DecodedQuartet = .{ .bytes = .{ first << 2 | second >> 4, 0, 0 }, .length = 1 };
    if (source[2] == '=') {
        if (source[3] != '=' or second & 15 != 0) return error.InvalidBase64Padding;
        return result;
    }
    const third = try sextet(source[2]);
    result.bytes[1] = second << 4 | third >> 2;
    result.length = 2;
    if (source[3] == '=') {
        if (third & 3 != 0) return error.InvalidBase64Padding;
        return result;
    }
    result.bytes[2] = third << 6 | try sextet(source[3]);
    result.length = 3;
    return result;
}

fn sextet(byte: u8) Error!u8 {
    return switch (byte) {
        'A'...'Z' => byte - 'A',
        'a'...'z' => byte - 'a' + 26,
        '0'...'9' => byte - '0' + 52,
        '+' => 62,
        '/' => 63,
        else => error.InvalidBase64Character,
    };
}

fn is_space(byte: u8) bool {
    return switch (byte) {
        ' ', '\t', '\n', '\r', 11, 12 => true,
        else => false,
    };
}

fn overlap(first: []const u8, second: []const u8) bool {
    if (first.len == 0 or second.len == 0) return false;
    const left = @intFromPtr(first.ptr);
    const right = @intFromPtr(second.ptr);
    return if (left <= right) right - left < first.len else left - right < second.len;
}

const profiles = [_][]const u8{
    "p256",  "p384",   "rsa2048",   "rsa3072",     "rsa4096",     "ec_rsa", "rsa_ec",
    "ed_ec", "ed_rsa", "rsa_ec_ed", "p256_sha384", "p384_sha256",
};
const tiny = begin_marker ++ "\nAA==\n" ++ end_marker;

fn expect_fixture(
    comptime name: []const u8,
    comptime role: []const u8,
    output: []u8,
    spans: []chain.Span,
) !void {
    const prefix = "testing/tls_profiles/" ++ name ++ "/" ++ role;
    const result = try decode(.{
        .source = @embedFile(prefix ++ ".pem"),
        .output = output,
        .spans = spans,
    });
    try std.testing.expectEqualSlices(u8, @embedFile(prefix ++ ".der"), result.bytes);
    try std.testing.expectEqual(@as(usize, 1), result.spans.len);
    try std.testing.expectEqual(@as(u32, 0), result.spans[0].start);
    try std.testing.expectEqual(result.bytes.len, result.spans[0].end);
    try std.testing.expectEqual(@intFromPtr(output.ptr), @intFromPtr(result.bytes.ptr));
    try std.testing.expectEqual(@intFromPtr(spans.ptr), @intFromPtr(result.spans.ptr));
}

test "PEM: independent profile PEM fixtures decode into exact borrowed DER spans" {
    var output: [certificate_bytes_max]u8 = undefined;
    var spans: [certificates_max]chain.Span = undefined;
    inline for (profiles) |name| {
        inline for (.{ "root", "issuer", "leaf" }) |role| {
            try expect_fixture(name, role, &output, &spans);
        }
    }
}

test "PEM: ASCII whitespace CRLF LF and direct concatenation preserve input order" {
    const first = begin_marker ++ "\r\n Z g = = \t\r\n" ++ end_marker;
    const second = begin_marker ++ "\nZm8=\n" ++ end_marker;
    const third = begin_marker ++ "\rZm9v\r" ++ end_marker;
    inline for (.{ first ++ second ++ third, third ++ first ++ second }) |source| {
        var output: [6]u8 = undefined;
        var spans: [3]chain.Span = undefined;
        const result = try decode(.{
            .source = source,
            .output = &output,
            .spans = &spans,
        });
        try std.testing.expectEqual(@as(usize, 3), result.spans.len);
        try std.testing.expectEqual(@as(usize, 6), result.bytes.len);
        const expected = if (source[begin_marker.len] == '\r' and
            source[begin_marker.len + 1] == 'Z') "fooffo" else "ffofoo";
        try std.testing.expectEqualSlices(u8, expected, result.bytes);
    }
    var output: [1]u8 = undefined;
    var spans: [1]chain.Span = undefined;
    _ = try decode(.{
        .source = " \t\r\n\x0b\x0c" ++ tiny ++ "\r\n ",
        .output = &output,
        .spans = &spans,
    });
}

fn reject(source: []const u8, expected: anyerror) !void {
    var output: [64]u8 = @splat(0xa5);
    var spans: [4]chain.Span = @splat(.{ .start = 99, .end = 99 });
    try std.testing.expectError(expected, decode(.{
        .source = source,
        .output = &output,
        .spans = &spans,
    }));
    for (output) |byte| try std.testing.expect(byte == 0 or byte == 0xa5);
    for (spans) |span| {
        try std.testing.expect((span.start == 0 and span.end == 0) or
            (span.start == 99 and span.end == 99));
    }
}

test "PEM: labels framing empty input and trailing data have explicit failures" {
    try reject("", error.EmptyPem);
    try reject(" \n\t\r", error.EmptyPem);
    try reject(begin_marker ++ end_marker, error.EmptyCertificate);
    try reject(
        "-----BEGIN PRIVATE KEY-----\nAA==\n-----END PRIVATE KEY-----",
        error.UnsupportedPemLabel,
    );
    try reject(
        "-----BEGIN TRUSTED CERTIFICATE-----AA==-----END TRUSTED CERTIFICATE-----",
        error.UnsupportedPemLabel,
    );
    try reject(begin_marker ++ "AA==-----END PUBLIC KEY-----", error.UnsupportedPemLabel);
    try reject("text" ++ tiny, error.InvalidPem);
    try reject(tiny ++ "text", error.TrailingPemData);
    try reject(tiny ++ "\x00", error.TrailingPemData);
    try reject(begin_marker ++ "AA==", error.TruncatedPem);
    for (0..tiny.len) |length| {
        var output: [1]u8 = undefined;
        var spans: [1]chain.Span = undefined;
        if (decode(.{
            .source = tiny[0..length],
            .output = &output,
            .spans = &spans,
        })) |_| {
            return error.TestUnexpectedResult;
        } else |_| {}
    }
}

test "PEM: base64 requires complete quartets canonical padding and zero unused bits" {
    for ([_][]const u8{
        "=AAA", "A=AA", "AA=A", "A===",     "====",  "Zh==",  "Zm9=",
        "AAA",  "AA",   "A",    "Zg==AA==", "Zm8=A", "Zg===",
    }) |encoded| {
        var source: [128]u8 = undefined;
        const input = try std.fmt.bufPrint(
            &source,
            "{s}{s}{s}",
            .{ begin_marker, encoded, end_marker },
        );
        try reject(input, error.InvalidBase64Padding);
    }
    for ([_][]const u8{ "AA?=", "AA_=", "AA-=", "AA\x00=", "AA\x80=" }) |encoded| {
        var source: [128]u8 = undefined;
        const input = try std.fmt.bufPrint(
            &source,
            "{s}{s}{s}",
            .{ begin_marker, encoded, end_marker },
        );
        if (std.mem.indexOfScalar(u8, encoded, '-') != null) {
            try reject(input, error.InvalidPem);
        } else try reject(input, error.InvalidBase64Character);
    }
}

test "PEM: capacity failures erase accepted prefixes and preserve caller sentinels" {
    var output: [4]u8 = @splat(0xa5);
    var spans: [2]chain.Span = @splat(.{ .start = 99, .end = 99 });
    try std.testing.expectError(error.BufferTooSmall, decode(.{
        .source = tiny,
        .output = output[0..0],
        .spans = &spans,
    }));
    try std.testing.expectError(error.BufferTooSmall, decode(.{
        .source = tiny,
        .output = &output,
        .spans = spans[0..0],
    }));
    try std.testing.expectError(error.TrailingPemData, decode(.{
        .source = tiny ++ "!",
        .output = &output,
        .spans = &spans,
    }));
    try std.testing.expectEqual(@as(u8, 0), output[0]);
    try std.testing.expectEqual(@as(u8, 0xa5), output[1]);
    try std.testing.expectEqual(chain.Span{ .start = 0, .end = 0 }, spans[0]);
    try std.testing.expectEqual(chain.Span{ .start = 99, .end = 99 }, spans[1]);
}

test "PEM: sixty four certificates admit exactly and the sixty fifth invalidates all output" {
    var source: [tiny.len * (certificates_max + 1)]u8 = undefined;
    for (0..certificates_max + 1) |index| {
        @memcpy(source[index * tiny.len ..][0..tiny.len], tiny);
    }
    var output: [certificates_max + 1]u8 = @splat(0xa5);
    var spans: [certificates_max + 1]chain.Span = undefined;
    const accepted = try decode(.{
        .source = source[0 .. tiny.len * certificates_max],
        .output = &output,
        .spans = &spans,
    });
    try std.testing.expectEqual(@as(usize, certificates_max), accepted.spans.len);
    for (accepted.spans, 0..) |span, index| {
        try std.testing.expectEqual(index, span.start);
        try std.testing.expectEqual(index + 1, span.end);
    }
    try std.testing.expectError(error.TooManyCertificates, decode(.{
        .source = &source,
        .output = &output,
        .spans = &spans,
    }));
    try std.testing.expect(std.mem.allEqual(u8, output[0..certificates_max], 0));
    try std.testing.expectEqual(@as(u8, 0xa5), output[certificates_max]);
}

test "PEM: per certificate decoded size is bounded independently of output capacity" {
    var payload: [certificate_bytes_max + 1]u8 = @splat(0x61);
    var encoded: [std.base64.standard.Encoder.calcSize(payload.len)]u8 = undefined;
    var source: [encoded.len + begin_marker.len + end_marker.len]u8 = undefined;
    var output: [certificate_bytes_max + 2]u8 = @splat(0xa5);
    var spans: [1]chain.Span = undefined;
    const valid = std.base64.standard.Encoder.encode(&encoded, payload[0..certificate_bytes_max]);
    const input = try std.fmt.bufPrint(
        &source,
        "{s}{s}{s}",
        .{ begin_marker, valid, end_marker },
    );
    const result = try decode(.{
        .source = input,
        .output = &output,
        .spans = &spans,
    });
    try std.testing.expectEqualSlices(u8, payload[0..certificate_bytes_max], result.bytes);
    @memset(&output, 0xa5);
    const large = std.base64.standard.Encoder.encode(&encoded, &payload);
    const oversized = try std.fmt.bufPrint(
        &source,
        "{s}{s}{s}",
        .{ begin_marker, large, end_marker },
    );
    try std.testing.expectError(error.CertificateTooLarge, decode(.{
        .source = oversized,
        .output = &output,
        .spans = &spans,
    }));
    try std.testing.expectEqual(@as(u8, 0xa5), output[certificate_bytes_max]);
    try std.testing.expectEqual(@as(u8, 0xa5), output[certificate_bytes_max + 1]);
}

test "PEM: oversized caller buffers and source admission never cause an unbounded clear" {
    const output = try std.testing.allocator.alloc(u8, decoded_bytes_max + 1);
    defer std.testing.allocator.free(output);
    @memset(output, 0xa5);
    var spans: [1]chain.Span = undefined;
    try std.testing.expectError(error.TrailingPemData, decode(.{
        .source = tiny ++ "!",
        .output = output,
        .spans = &spans,
    }));
    try std.testing.expectEqual(@as(u8, 0), output[0]);
    try std.testing.expectEqual(@as(u8, 0xa5), output[1]);
    try std.testing.expectEqual(@as(u8, 0xa5), output[output.len - 1]);
    const source = try std.testing.allocator.alloc(u8, source_bytes_max + 1);
    defer std.testing.allocator.free(source);
    try std.testing.expectError(error.InputTooLarge, decode(.{
        .source = source,
        .output = output,
        .spans = &spans,
    }));
    try std.testing.expectEqual(@as(u8, 0xa5), output[output.len - 1]);
}

test "PEM: overlapping source output and spans are rejected before mutation" {
    var buffer: [256]u8 align(@alignOf(chain.Span)) = @splat(0xa5);
    @memcpy(buffer[0..tiny.len], tiny);
    const before = buffer;
    var spans: [1]chain.Span = undefined;
    try std.testing.expectError(error.BufferOverlap, decode(.{
        .source = buffer[0..tiny.len],
        .output = buffer[1..],
        .spans = &spans,
    }));
    const borrowed = std.mem.bytesAsSlice(chain.Span, buffer[0..@sizeOf(chain.Span)]);
    var output: [64]u8 = undefined;
    try std.testing.expectError(error.BufferOverlap, decode(.{
        .source = buffer[0..tiny.len],
        .output = &output,
        .spans = borrowed,
    }));
    try std.testing.expectError(error.BufferOverlap, decode(.{
        .source = tiny,
        .output = &buffer,
        .spans = borrowed,
    }));
    try std.testing.expectEqualSlices(u8, &before, &buffer);
}

const StackBuffers = struct {
    output: [decoded_bytes_max]u8,
    spans: [certificates_max]chain.Span,
};
const StackCheck = struct {
    buffers: *StackBuffers,
    failure: ?anyerror = null,

    fn run(self: *StackCheck) void {
        self.check() catch |err| {
            self.failure = err;
        };
    }

    fn check(self: *StackCheck) !void {
        inline for (profiles) |name| {
            try expect_fixture(name, "root", &self.buffers.output, &self.buffers.spans);
        }
    }
};

test "PEM: caller owned buffers permit a 256 KiB worker without a giant temporary" {
    const buffers = try std.testing.allocator.create(StackBuffers);
    defer std.testing.allocator.destroy(buffers);
    var task: StackCheck = .{ .buffers = buffers };
    const worker = try std.Thread.spawn(.{ .stack_size = 256 * 1024 }, StackCheck.run, .{&task});
    worker.join();
    if (task.failure) |err| return err;
}

fn fuzz_pem(_: void, smith: *std.testing.Smith) !void {
    var source: [4096]u8 = undefined;
    var output: [certificate_bytes_max]u8 = @splat(0xa5);
    var spans: [certificates_max]chain.Span = @splat(.{ .start = 99, .end = 99 });
    const original = @embedFile("testing/tls_profiles/p256/root.pem");
    var length: usize = undefined;
    if (smith.value(bool)) {
        @memcpy(source[0..original.len], original);
        length = if (smith.value(bool)) original.len else smith.index(original.len + 1);
        for (0..smith.index(8)) |_| {
            if (length != 0) source[smith.index(length)] = smith.value(u8);
        }
    } else {
        length = smith.index(source.len + 1);
        for (source[0..length]) |*byte| byte.* = smith.value(u8);
    }
    const result = decode(.{
        .source = source[0..length],
        .output = &output,
        .spans = &spans,
    }) catch {
        for (output) |byte| try std.testing.expect(byte == 0 or byte == 0xa5);
        return;
    };
    try std.testing.expect(result.spans.len > 0 and result.spans.len <= certificates_max);
    var previous: u32 = 0;
    for (result.spans) |span| {
        try std.testing.expectEqual(previous, span.start);
        try std.testing.expect(span.end > span.start and span.end <= result.bytes.len);
        try std.testing.expect(span.end - span.start <= certificate_bytes_max);
        previous = span.end;
    }
    try std.testing.expectEqual(result.bytes.len, previous);
}

test "PEM: bounded hostile framing base64 capacity and truncation fuzz" {
    try std.testing.fuzz({}, fuzz_pem, .{});
}

test "PEM: aggregate one MiB decoded bound admits sixty four maximal certificates" {
    const payload: [certificate_bytes_max]u8 = @splat(0x61);
    var encoded: [std.base64.standard.Encoder.calcSize(payload.len)]u8 = undefined;
    const base64 = std.base64.standard.Encoder.encode(&encoded, &payload);
    var certificate: [encoded.len + begin_marker.len + end_marker.len]u8 = undefined;
    const block = try std.fmt.bufPrint(
        &certificate,
        "{s}{s}{s}",
        .{ begin_marker, base64, end_marker },
    );
    const source = try std.testing.allocator.alloc(u8, block.len * certificates_max);
    defer std.testing.allocator.free(source);
    for (0..certificates_max) |index| {
        @memcpy(source[index * block.len ..][0..block.len], block);
    }
    const output = try std.testing.allocator.alloc(u8, decoded_bytes_max + 1);
    defer std.testing.allocator.free(output);
    output[decoded_bytes_max] = 0xa5;
    var spans: [certificates_max]chain.Span = undefined;
    const result = try decode(.{ .source = source, .output = output, .spans = &spans });
    try std.testing.expectEqual(@as(usize, decoded_bytes_max), result.bytes.len);
    try std.testing.expect(std.mem.allEqual(u8, result.bytes, 0x61));
    for (result.spans, 0..) |span, index| {
        try std.testing.expectEqual(index * certificate_bytes_max, span.start);
        try std.testing.expectEqual((index + 1) * certificate_bytes_max, span.end);
    }
    try std.testing.expectEqual(@as(u8, 0xa5), output[decoded_bytes_max]);
}
