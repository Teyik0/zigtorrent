const std = @import("std");
const flate = std.compress.flate;

pub const Encoding = enum { identity, gzip, deflate };

pub const decoded_bytes_max = 65536;

pub const Error = error{
    HttpContentDecodingFailed,
    HttpDecodedBodyTooLarge,
};

pub fn from_header(value: []const u8) ?Encoding {
    if (std.ascii.eqlIgnoreCase(value, "identity")) return .identity;
    if (std.ascii.eqlIgnoreCase(value, "gzip")) return .gzip;
    if (std.ascii.eqlIgnoreCase(value, "x-gzip")) return .gzip;
    if (std.ascii.eqlIgnoreCase(value, "deflate")) return .deflate;
    return null;
}

pub const DecodeOptions = struct {
    encoding: Encoding,
    decoded_bytes_max: usize = decoded_bytes_max,
};

pub fn decode(options: DecodeOptions, source: []const u8, output: []u8) Error![]const u8 {
    switch (options.encoding) {
        .identity => {
            if (source.len > options.decoded_bytes_max) return error.HttpDecodedBodyTooLarge;
            return source;
        },
        .gzip => return inflate(.gzip, source, bounded(output, options)),
        .deflate => {
            const container: flate.Container = if (zlib_header(source)) .zlib else .raw;
            return inflate(container, source, bounded(output, options));
        },
    }
}

fn bounded(output: []u8, options: DecodeOptions) []u8 {
    return output[0..@min(output.len, options.decoded_bytes_max)];
}

fn zlib_header(source: []const u8) bool {
    if (source.len < 2) return false;
    const method = source[0] & 0x0f;
    const window = source[0] >> 4;
    const check = (@as(u16, source[0]) << 8) | source[1];
    return method == 8 and window <= 7 and check % 31 == 0 and source[1] & 0x20 == 0;
}

fn inflate(container: flate.Container, source: []const u8, output: []u8) Error![]const u8 {
    var input: std.Io.Reader = .fixed(source);
    var writer: std.Io.Writer = .fixed(output);
    var decompress: flate.Decompress = .init(&input, container, &.{});
    _ = decompress.reader.streamRemaining(&writer) catch |err| switch (err) {
        error.WriteFailed => return error.HttpDecodedBodyTooLarge,
        error.ReadFailed => return error.HttpContentDecodingFailed,
    };
    if (input.seek != input.end) return error.HttpContentDecodingFailed;
    const decoded = writer.buffered();
    if (!checksum_valid(decompress.container_metadata, decoded)) {
        return error.HttpContentDecodingFailed;
    }
    return decoded;
}

fn checksum_valid(metadata: flate.Container.Metadata, decoded: []const u8) bool {
    return switch (metadata) {
        .raw => true,
        .gzip => |gzip| gzip.crc == std.hash.Crc32.hash(decoded) and
            gzip.count == @as(u32, @truncate(decoded.len)),
        .zlib => |zlib| zlib.adler == std.hash.Adler32.hash(decoded),
    };
}

const test_plain = "d8:intervali1800e5:peers6:\x7f\x00\x00\x01\x1a\xe1e";
const test_gzip =
    "\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\xff\x4b\xb1\xb0\xca\xcc\x2b\x49\x2d\x2a\x4b" ++
    "\xcc\xc9\x34\xb4\x30\x30\x48\x35\xb5\x2a\x48\x4d\x2d\x2a\x36\xb3\xaa\x67\x60\x60" ++
    "\x94\x7a\x98\x0a\x00\xc0\x54\x9b\xa3\x21\x00\x00\x00";
const test_zlib =
    "\x78\x9c\x4b\xb1\xb0\xca\xcc\x2b\x49\x2d\x2a\x4b\xcc\xc9\x34\xb4\x30\x30\x48\x35" ++
    "\xb5\x2a\x48\x4d\x2d\x2a\x36\xb3\xaa\x67\x60\x60\x94\x7a\x98\x0a\x00\xbd\xdb\x0a" ++
    "\xb1";
const test_raw =
    "\x4b\xb1\xb0\xca\xcc\x2b\x49\x2d\x2a\x4b\xcc\xc9\x34\xb4\x30\x30\x48\x35\xb5\x2a" ++
    "\x48\x4d\x2d\x2a\x36\xb3\xaa\x67\x60\x60\x94\x7a\x98\x0a\x00";
const test_bomb =
    "\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\xff\xed\xc1\x31\x01\x00\x00\x00\xc2\xa0\xac" ++
    "\xeb\x5f\xc2\x1a\x1e\x40\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00" ++
    "\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00" ++
    "\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00" ++
    "\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00" ++
    "\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00" ++
    "\x00\x00\x00\xaf\x06\x87\xfa\xe2\x1b\xa0\x86\x01\x00";

test "HTTP encoding: gzip zlib and raw deflate decode into the caller buffer" {
    var output: [256]u8 = undefined;
    for ([_]struct { Encoding, []const u8 }{
        .{ .gzip, test_gzip },
        .{ .deflate, test_zlib },
        .{ .deflate, test_raw },
        .{ .identity, test_plain },
    }) |case| {
        const decoded = try decode(.{ .encoding = case[0] }, case[1], &output);
        try std.testing.expectEqualStrings(test_plain, decoded);
    }
    const decoded = try decode(.{ .encoding = .gzip }, test_gzip, &output);
    try std.testing.expectEqual(@intFromPtr(&output), @intFromPtr(decoded.ptr));
}

test "HTTP encoding: expansion limit rejects bombs and exact limits succeed" {
    var output: [decoded_bytes_max]u8 = undefined;
    try std.testing.expectError(
        error.HttpDecodedBodyTooLarge,
        decode(.{ .encoding = .gzip }, test_bomb, &output),
    );
    try std.testing.expectError(error.HttpDecodedBodyTooLarge, decode(.{
        .encoding = .gzip,
        .decoded_bytes_max = test_plain.len - 1,
    }, test_gzip, &output));
    const exact = try decode(.{
        .encoding = .gzip,
        .decoded_bytes_max = test_plain.len,
    }, test_gzip, &output);
    try std.testing.expectEqualStrings(test_plain, exact);
    try std.testing.expectError(error.HttpDecodedBodyTooLarge, decode(.{
        .encoding = .identity,
        .decoded_bytes_max = 1,
    }, test_plain, &output));
}

test "HTTP encoding: truncated corrupted and trailing streams reject explicitly" {
    var output: [256]u8 = undefined;
    for (0..test_gzip.len) |length| {
        try std.testing.expectError(
            error.HttpContentDecodingFailed,
            decode(.{ .encoding = .gzip }, test_gzip[0..length], &output),
        );
    }
    var corrupted = test_gzip.*;
    corrupted[corrupted.len - 5] ^= 0xff;
    try std.testing.expectError(
        error.HttpContentDecodingFailed,
        decode(.{ .encoding = .gzip }, &corrupted, &output),
    );
    try std.testing.expectError(
        error.HttpContentDecodingFailed,
        decode(.{ .encoding = .gzip }, test_gzip ++ "x", &output),
    );
    var corrupted_zlib = test_zlib.*;
    corrupted_zlib[corrupted_zlib.len - 1] ^= 0xff;
    try std.testing.expectError(
        error.HttpContentDecodingFailed,
        decode(.{ .encoding = .deflate }, &corrupted_zlib, &output),
    );
    try std.testing.expectError(
        error.HttpContentDecodingFailed,
        decode(.{ .encoding = .gzip }, test_plain, &output),
    );
}

test "HTTP encoding: header names map only supported codings" {
    try std.testing.expectEqual(Encoding.gzip, from_header("GZIP").?);
    try std.testing.expectEqual(Encoding.gzip, from_header("x-gzip").?);
    try std.testing.expectEqual(Encoding.deflate, from_header("deflate").?);
    try std.testing.expectEqual(Encoding.identity, from_header("Identity").?);
    try std.testing.expect(from_header("br") == null);
    try std.testing.expect(from_header("gzip, gzip") == null);
}

test "HTTP encoding: fuzz hostile compressed bodies stay inside the caller buffer" {
    try std.testing.fuzz({}, fuzz_decode, .{});
}

fn fuzz_decode(_: void, smith: *std.testing.Smith) !void {
    var source: [256]u8 = undefined;
    const length = smith.index(source.len + 1);
    for (source[0..length]) |*byte| byte.* = smith.value(u8);
    if (smith.value(bool) and length >= 10) @memcpy(source[0..10], test_gzip[0..10]);
    var output: [1024]u8 = undefined;
    const limit = smith.index(output.len + 1);
    const encoding: Encoding = if (smith.value(bool)) .gzip else .deflate;
    const decoded = decode(.{
        .encoding = encoding,
        .decoded_bytes_max = limit,
    }, source[0..length], &output) catch return;
    try std.testing.expect(decoded.len <= limit);
}
