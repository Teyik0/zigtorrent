const std = @import("std");
const bundle = @import("../crypto/trust_bundle.zig");
const certificate = @import("../crypto/certificate.zig");
const chain = @import("../crypto/chain.zig");
const errors = @import("errors.zig");
const trust_store = @import("../session/trust_store.zig");

pub const record_bytes = 16;
pub const digest_bytes = 32;
pub const output_bytes_max = 16 + (record_bytes + digest_bytes) * chain.roots_max + digest_bytes;
pub const bundled_roots = @embedFile("../crypto/roots/bundled.der");
pub const Request = struct { session: u32, source: []const u8, bundled: bool = false };

const flag_bundled = 1;

pub fn decode(source: []const u8) !Request {
    if (source.len < 40 or !std.mem.eql(u8, source[0..4], "ZTE1"))
        return error.InvalidEngineRequest;
    if (read(source, 4) != 37) return error.InvalidEngineOperation;
    for ([_]usize{ 16, 20, 24, 28, 32 }) |offset|
        if (read(source, offset) != 0) return error.InvalidEngineRequest;
    const flags = read(source, 8);
    const length = read(source, 12);
    const session = read(source, 36);
    if (flags == flag_bundled) {
        if (length != 0 or source.len != 40) return error.InvalidEngineRequest;
        return .{ .session = session, .source = bundled_roots, .bundled = true };
    }
    if (flags != 0) return error.InvalidEngineRequest;
    if (length == 0 or length > bundle.bytes_max or source.len != 40 + length)
        return error.InvalidEngineRequest;
    return .{ .session = session, .source = source[40..] };
}

pub fn append_digests(source: []const u8, encoded: []const u8, output: []u8) ![]const u8 {
    if (output.len < digest_bytes) return error.BufferTooSmall;
    var admitted = std.crypto.hash.sha2.Sha256.init(.{});
    var length: usize = digest_bytes;
    for (0..record_count(encoded)) |index| {
        const offset = 16 + index * record_bytes;
        const start = read(encoded, offset);
        const certificate_bytes = source[start..][0..read(encoded, offset + 4)];
        if (read(encoded, offset + 8) == 0) {
            admitted.update(certificate_bytes);
            continue;
        }
        if (output.len < length + digest_bytes) return error.BufferTooSmall;
        std.crypto.hash.sha2.Sha256.hash(certificate_bytes, output[length..][0..digest_bytes], .{});
        length += digest_bytes;
    }
    admitted.final(output[0..digest_bytes]);
    return output[0..length];
}

pub fn record_count(encoded: []const u8) u32 {
    return read(encoded, 8);
}

pub fn encode(session: u32, source: []const u8, output: []u8) ![]const u8 {
    var spans: [chain.roots_max]chain.Span = undefined;
    const framed = try bundle.frame(source, &spans);
    const length = 16 + record_bytes * framed.spans.len;
    if (output.len < length) return error.BufferTooSmall;
    const destination = output[0..length];
    const source_address = @intFromPtr(source.ptr);
    const output_address = @intFromPtr(destination.ptr);
    const overlap = if (source_address <= output_address)
        output_address - source_address < source.len
    else
        source_address - output_address < destination.len;
    if (overlap) return error.BufferOverlap;
    @memset(destination, 0);
    @memcpy(destination[0..4], "ZTA1");
    write(destination, 4, session);
    write(destination, 8, @intCast(framed.spans.len));
    write(destination, 12, record_bytes);
    for (framed.spans, 0..) |span, index| {
        const offset = 16 + index * record_bytes;
        write(destination, offset, span.start);
        write(destination, offset + 4, span.end - span.start);
        _ = certificate.parse_anchor(source[span.start..span.end]) catch |err| {
            write(destination, offset + 8, @backingInt(errors.from_name(@errorName(err))) + 1);
            continue;
        };
    }
    return destination;
}

pub const roots_max = chain.roots_max;

pub fn accepted(encoded: []const u8, parts: []trust_store.Part) []const trust_store.Part {
    const count = read(encoded, 8);
    const stride = read(encoded, 12);
    std.debug.assert(count <= parts.len);
    var length: usize = 0;
    for (0..count) |index| {
        const offset = 16 + index * stride;
        if (read(encoded, offset + 8) != 0) continue;
        const start = read(encoded, offset);
        parts[length] = .{ .start = start, .end = start + read(encoded, offset + 4) };
        length += 1;
    }
    return parts[0..length];
}

fn read(source: []const u8, offset: usize) u32 {
    return std.mem.readInt(u32, source[offset..][0..4], .little);
}

fn write(output: []u8, offset: usize, value: u32) void {
    std.mem.writeInt(u32, output[offset..][0..4], value, .little);
}

test "native trust: rejected anchor has an explicit error and cannot hide a later valid anchor" {
    const unsupported = @embedFile("../crypto/testing/public_roots/anchor-ecdsa-sha512.der");
    const supported = @embedFile("../crypto/testing/public_chains/letsencrypt-x1-root.der");
    const bytes = unsupported.* ++ supported.*;
    var output: [output_bytes_max]u8 = undefined;
    const encoded = try encode(17, &bytes, &output);
    try std.testing.expectEqualSlices(u8, "ZTA1", encoded[0..4]);
    try std.testing.expectEqual(@as(u32, 17), read(encoded, 4));
    try std.testing.expectEqual(@as(u32, 2), read(encoded, 8));
    try std.testing.expectEqual(@as(u32, 0), read(encoded, 16));
    try std.testing.expectEqual(@as(u32, unsupported.len), read(encoded, 20));
    try std.testing.expectEqual(
        @backingInt(errors.Code.UnsupportedCertificateAlgorithm) + 1,
        read(encoded, 24),
    );
    try std.testing.expectEqual(@as(u32, unsupported.len), read(encoded, 32));
    try std.testing.expectEqual(@as(u32, supported.len), read(encoded, 36));
    try std.testing.expectEqual(@as(u32, 0), read(encoded, 40));
    try std.testing.expectError(error.BufferTooSmall, encode(17, &bytes, output[0..47]));
    var alias = bytes;
    try std.testing.expectError(error.BufferOverlap, encode(17, &alias, &alias));
    const truncated = supported.* ++ "\x30\x01";
    try std.testing.expectError(error.InvalidDer, encode(17, truncated, &output));
}

test "native trust: request framing rejects reserved fields truncation and empty payload" {
    var bytes: [43]u8 = @splat(0);
    @memcpy(bytes[0..4], "ZTE1");
    write(&bytes, 4, 37);
    write(&bytes, 12, 3);
    write(&bytes, 36, 17);
    const request = try decode(&bytes);
    try std.testing.expectEqual(@as(u32, 17), request.session);
    try std.testing.expectEqualSlices(u8, bytes[40..], request.source);
    for (0..bytes.len) |length|
        try std.testing.expectError(error.InvalidEngineRequest, decode(bytes[0..length]));
    for ([_]usize{ 8, 16, 20, 24, 28, 32 }) |offset| {
        write(&bytes, offset, 1);
        try std.testing.expectError(error.InvalidEngineRequest, decode(&bytes));
        write(&bytes, offset, 0);
    }
    write(&bytes, 12, 0);
    try std.testing.expectError(error.InvalidEngineRequest, decode(bytes[0..40]));
}

test "native trust: bundled requests carry no payload and admit the embedded roots" {
    var bytes: [40]u8 = @splat(0);
    @memcpy(bytes[0..4], "ZTE1");
    write(&bytes, 4, 37);
    write(&bytes, 8, flag_bundled);
    write(&bytes, 36, 17);
    const request = try decode(&bytes);
    try std.testing.expect(request.bundled);
    try std.testing.expectEqual(bundled_roots.ptr, request.source.ptr);
    write(&bytes, 8, 2);
    try std.testing.expectError(error.InvalidEngineRequest, decode(&bytes));
    write(&bytes, 8, flag_bundled);
    write(&bytes, 12, 3);
    try std.testing.expectError(error.InvalidEngineRequest, decode(&bytes));
    var output: [output_bytes_max]u8 = undefined;
    const encoded = try encode(17, bundled_roots, &output);
    var digests: [output_bytes_max]u8 = undefined;
    const appended = try append_digests(bundled_roots, encoded, &digests);
    var expected: [digest_bytes]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bundled_roots, &expected, .{});
    try std.testing.expectEqualSlices(u8, &expected, appended);
    for (0..record_count(encoded)) |index|
        try std.testing.expectEqual(@as(u32, 0), read(encoded, 16 + index * record_bytes + 8));
}
