const std = @import("std");
const certificate = @import("certificate.zig");
const chain = @import("chain.zig");
const der = @import("der.zig");

pub const bytes_max = 256 * 1024;

pub const Cache = struct {
    spans: [chain.roots_max]chain.Span = undefined,
    digest: [32]u8 = undefined,
    count: u16 = 0,

    pub fn prepare(self: *Cache, source: []const u8) !chain.Certificates {
        if (overlaps(source, std.mem.asBytes(self))) return error.BufferOverlap;
        errdefer self.count = 0;
        if (source.len == 0) return error.TlsTrustRequired;
        if (source.len > bytes_max) return error.InputTooLarge;
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(source, &digest, .{});
        if (self.count != 0 and std.mem.eql(u8, &digest, &self.digest)) {
            return .{ .bytes = source, .spans = self.spans[0..self.count] };
        }
        self.count = 0;
        const prepared = try parse(source, &self.spans);
        self.digest = digest;
        self.count = @intCast(prepared.spans.len);
        return prepared;
    }
};

pub fn parse(source: []const u8, spans: []chain.Span) !chain.Certificates {
    const framed = try frame(source, spans);
    errdefer @memset(spans[0..framed.spans.len], .{ .start = 0, .end = 0 });
    for (framed.spans) |span|
        _ = try certificate.parse_anchor(source[span.start..span.end]);
    return framed;
}

pub fn frame(source: []const u8, spans: []chain.Span) !chain.Certificates {
    if (source.len == 0) return error.TlsTrustRequired;
    if (source.len > bytes_max) return error.InputTooLarge;
    const output = spans[0..@min(spans.len, chain.roots_max)];
    if (overlaps(source, std.mem.sliceAsBytes(output))) return error.BufferOverlap;
    var count: usize = 0;
    var offset: u32 = 0;
    errdefer @memset(output[0..count], .{ .start = 0, .end = 0 });
    while (offset < source.len) {
        if (count == chain.roots_max) return error.TooManyCertificates;
        if (count == output.len) return error.BufferTooSmall;
        const remaining = source[offset..];
        const window = remaining[0..@min(remaining.len, certificate.bytes_max)];
        const element = try der.read(window, 0);
        output[count] = .{ .start = offset, .end = offset + element.end };
        count += 1;
        offset += element.end;
    }
    return .{ .bytes = source, .spans = output[0..count] };
}

fn overlaps(left: []const u8, right: []const u8) bool {
    if (left.len == 0 or right.len == 0) return false;
    const first = @intFromPtr(left.ptr);
    const second = @intFromPtr(right.ptr);
    return if (first <= second) second - first < left.len else first - second < right.len;
}

test "trust cache: identical bytes at a new address borrow the current source" {
    const root = @embedFile("testing/public_chains/letsencrypt-x1-root.der");
    var first = root.*;
    var second = first;
    var cache: Cache = .{};
    const initial = try cache.prepare(&first);
    const reused = try cache.prepare(&second);
    try std.testing.expectEqual(@intFromPtr(&first), @intFromPtr(initial.bytes.ptr));
    try std.testing.expectEqual(@intFromPtr(&second), @intFromPtr(reused.bytes.ptr));
    try std.testing.expectEqualSlices(chain.Span, initial.spans, reused.spans);
    try std.testing.expectEqual(@as(u16, 1), cache.count);
}

test "trust cache: same buffer mutations invalidate admission of unrelated trailing roots" {
    const root = @embedFile("testing/public_chains/letsencrypt-x1-root.der");
    var source = root.* ++ root.*;
    var cache: Cache = .{};
    _ = try cache.prepare(&source);
    try std.testing.expectEqual(@as(u16, 2), cache.count);
    source[root.len] = 0x31;
    try std.testing.expectError(error.InvalidDer, cache.prepare(&source));
    try std.testing.expectEqual(@as(u16, 0), cache.count);
    source[root.len] = 0x30;
    _ = try cache.prepare(&source);
    const unsupported = @embedFile("testing/public_roots/anchor-ecdsa-sha512.der");
    try std.testing.expectError(error.UnsupportedCertificateAlgorithm, cache.prepare(unsupported));
    try std.testing.expectEqual(@as(u16, 0), cache.count);
    _ = try cache.prepare(&source);
    try std.testing.expectError(error.TlsTrustRequired, cache.prepare(&.{}));
    try std.testing.expectEqual(@as(u16, 0), cache.count);
}

test "trust cache: oversized inputs and overlapping state reject before publishing admission" {
    var cache: Cache = .{};
    const excessive: [bytes_max + 1]u8 = @splat(0);
    try std.testing.expectError(error.InputTooLarge, cache.prepare(&excessive));
    try std.testing.expectEqual(@as(u16, 0), cache.count);
    const state = std.mem.asBytes(&cache);
    try std.testing.expectError(error.BufferOverlap, cache.prepare(state));
}

test "trust cache: bounded mutable input agrees with fresh admission" {
    try std.testing.fuzz({}, struct {
        fn run(_: void, smith: *std.testing.Smith) !void {
            const root = @embedFile("testing/public_chains/letsencrypt-x1-root.der");
            var source = root.*;
            var cache: Cache = .{};
            _ = try cache.prepare(root);
            source[smith.index(source.len)] ^= smith.value(u8);
            var spans: [chain.roots_max]chain.Span = undefined;
            const expected = parse(&source, &spans) catch |err| {
                try std.testing.expectError(err, cache.prepare(&source));
                try std.testing.expectEqual(@as(u16, 0), cache.count);
                return;
            };
            const actual = try cache.prepare(&source);
            try std.testing.expectEqualSlices(chain.Span, expected.spans, actual.spans);
            try std.testing.expectEqual(@intFromPtr(&source), @intFromPtr(actual.bytes.ptr));
            var relocated = source;
            const reused = try cache.prepare(&relocated);
            try std.testing.expectEqual(@intFromPtr(&relocated), @intFromPtr(reused.bytes.ptr));
        }
    }.run, .{});
}

test "trust bundle: multiple signed roots borrow exact DER and bounded caller spans" {
    const first = @embedFile("testing/public_roots/godaddy-g2.der");
    const second = @embedFile("testing/public_chains/letsencrypt-x1-root.der");
    const source = first.* ++ second.*;
    var spans: [chain.roots_max]chain.Span = undefined;
    const parsed = try parse(&source, &spans);
    try std.testing.expectEqual(@as(usize, 2), parsed.spans.len);
    try std.testing.expectEqual(@intFromPtr(&source), @intFromPtr(parsed.bytes.ptr));
    try std.testing.expectEqualSlices(u8, first, source[spans[0].start..spans[0].end]);
    try std.testing.expectEqualSlices(u8, second, source[spans[1].start..spans[1].end]);
    try std.testing.expectError(error.BufferTooSmall, parse(&source, spans[0..1]));
    try std.testing.expectEqual(chain.Span{ .start = 0, .end = 0 }, spans[0]);
    try std.testing.expectError(error.TlsTrustRequired, parse(&.{}, &spans));
    const excessive: [bytes_max + 1]u8 = @splat(0);
    try std.testing.expectError(error.InputTooLarge, parse(&excessive, &spans));
}

test "trust bundle: malformed trailing root invalidates previously prepared spans" {
    const root = @embedFile("testing/public_chains/letsencrypt-x1-root.der");
    const source = root.* ++ "\x30\x01";
    var spans: [chain.roots_max]chain.Span = undefined;
    try std.testing.expectError(error.InvalidDer, parse(source, &spans));
    try std.testing.expectEqual(chain.Span{ .start = 0, .end = 0 }, spans[0]);
}

test "trust bundle: matching public anchor after unrelated authority authenticates exact chain" {
    const leaf = @embedFile("testing/public_chains/letsencrypt-x1-certificate-0.der");
    const first = @embedFile("testing/public_chains/letsencrypt-x1-certificate-1.der");
    const second = @embedFile("testing/public_chains/letsencrypt-x1-certificate-2.der");
    const unrelated = @embedFile("testing/public_roots/godaddy-g2.der");
    const root = @embedFile("testing/public_chains/letsencrypt-x1-root.der");
    const source = leaf.* ++ first.* ++ second.*;
    const authorities = unrelated.* ++ root.*;
    var spans: [chain.roots_max]chain.Span = undefined;
    var workspace: chain.Workspace = undefined;
    var options: chain.Options = .{
        .chain = .{ .bytes = &source, .spans = &.{
            .{ .start = 0, .end = leaf.len },
            .{ .start = leaf.len, .end = leaf.len + first.len },
            .{ .start = leaf.len + first.len, .end = source.len },
        } },
        .roots = try parse(&authorities, &spans),
        .hostname = "valid.x1.test-certs.letsencrypt.org",
        .now_sec = 1793796080,
    };
    try std.testing.expectEqual(@as(u8, 1), (try chain.verify(options, &workspace)).anchor_index);
    options.hostname = "untrusted.invalid";
    try std.testing.expectError(error.CertificateHostMismatch, chain.verify(options, &workspace));
}

test "trust bundle: overlapping span output rejects before mutation" {
    const root = @embedFile("testing/public_chains/letsencrypt-x1-root.der");
    var storage: [root.len]u8 align(@alignOf(chain.Span)) = root.*;
    const spans: []chain.Span = @alignCast(std.mem.bytesAsSlice(chain.Span, storage[0..8]));
    try std.testing.expectError(error.BufferOverlap, parse(&storage, spans));
    try std.testing.expectEqualSlices(u8, root, &storage);
}

test "trust bundle: root count rejects beyond fixed capacity and clears partial output" {
    const factory = @import("testing/certificates.zig");
    var certificate_buffer: [factory.bytes_max]u8 = undefined;
    const root = try factory.create(.{
        .subject = "x",
        .issuer = "x",
        .subject_seed = @splat(1),
        .issuer_seed = @splat(1),
        .is_ca = true,
    }, &certificate_buffer);
    var source: [bytes_max]u8 = undefined;
    try std.testing.expect(root.len * (chain.roots_max + 1) <= source.len);
    for (0..chain.roots_max + 1) |index|
        @memcpy(source[index * root.len ..][0..root.len], root);
    var spans: [chain.roots_max]chain.Span = undefined;
    const accepted = try parse(source[0 .. root.len * chain.roots_max], &spans);
    try std.testing.expect(accepted.bytes.len > certificate.bytes_max);
    try std.testing.expectEqual(chain.roots_max, accepted.spans.len);
    try std.testing.expectError(
        error.TooManyCertificates,
        parse(source[0 .. root.len * (chain.roots_max + 1)], &spans),
    );
    for (spans) |span| try std.testing.expectEqual(chain.Span{ .start = 0, .end = 0 }, span);
}

test "trust bundle: large store does not increase the individual DER certificate limit" {
    const root = @embedFile("testing/public_chains/letsencrypt-x1-root.der");
    var source: [root.len + certificate.bytes_max + 4]u8 = @splat(0);
    @memcpy(source[0..root.len], root);
    @memcpy(source[root.len..][0..4], &[_]u8{ 0x30, 0x82, 0x40, 0x00 });
    var spans: [chain.roots_max]chain.Span = undefined;
    try std.testing.expectError(error.InvalidDer, parse(&source, &spans));
    try std.testing.expectEqual(chain.Span{ .start = 0, .end = 0 }, spans[0]);
}

test "trust bundle: bounded hostile bytes cannot publish out of range root spans" {
    try std.testing.fuzz({}, struct {
        fn run(_: void, smith: *std.testing.Smith) !void {
            var buffer: [bytes_max + 1]u8 = undefined;
            const length = smith.index(buffer.len + 1);
            for (buffer[0..length]) |*byte| byte.* = smith.value(u8);
            var spans: [chain.roots_max]chain.Span = undefined;
            const source = buffer[0..length];
            const parsed = parse(source, &spans) catch return;
            try std.testing.expect(parsed.spans.len > 0 and parsed.spans.len <= chain.roots_max);
            var offset: u32 = 0;
            for (parsed.spans) |span| {
                try std.testing.expectEqual(offset, span.start);
                try std.testing.expect(span.start < span.end and span.end <= source.len);
                offset = span.end;
            }
            try std.testing.expectEqual(source.len, offset);
        }
    }.run, .{});
}
