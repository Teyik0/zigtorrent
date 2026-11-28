const std = @import("std");
const in_place = @import("../io/in_place.zig");
const bencode = @import("../bencode.zig");
const chain = @import("../crypto/chain.zig");
const certificate = @import("../crypto/certificate.zig");
const pem = @import("../crypto/pem.zig");

pub const key = "ssl-cert";
pub const pem_bytes_max = 64 * 1024;
pub const roots_max = 4;
pub const root_bytes_max = roots_max * chain.certificate_bytes_max;

pub const Error = error{
    SslCertificateNotString,
    SslCertificateTooLarge,
    SslCertificateInvalid,
    InfoNotDictionary,
};

pub fn extract(info_bytes: []const u8, nodes: []bencode.Node) !?[]const u8 {
    const tree = try bencode.parse_with_buffer(info_bytes, nodes, .{
        .dict_keys_max = bencode.dict_keys_limit,
    });
    const root = tree.root() orelse return error.InfoNotDictionary;
    if (root.data != .dict) return error.InfoNotDictionary;
    const index = tree.get(tree.root_index, key) orelse return null;
    const node = tree.get_node(index) orelse return error.SslCertificateNotString;
    const span = switch (node.data) {
        .string => |value| value,
        else => return error.SslCertificateNotString,
    };
    const text = tree.bytes(span) orelse return error.SslCertificateNotString;
    if (text.len == 0) return error.SslCertificateInvalid;
    if (text.len > pem_bytes_max) return error.SslCertificateTooLarge;
    return text;
}

pub fn scan(info_bytes: []const u8) !?[]const u8 {
    if (info_bytes.len < 2 or info_bytes[0] != 'd') return error.InfoNotDictionary;
    var cursor: usize = 1;
    while (cursor < info_bytes.len and info_bytes[cursor] != 'e') {
        const name = try scan_string(info_bytes, &cursor);
        if (!std.mem.eql(u8, name, key)) {
            try skip_value(info_bytes, &cursor);
            continue;
        }
        if (cursor >= info_bytes.len) return error.InvalidInfoEncoding;
        if (!std.ascii.isDigit(info_bytes[cursor])) return error.SslCertificateNotString;
        const text = try scan_string(info_bytes, &cursor);
        if (text.len == 0) return error.SslCertificateInvalid;
        if (text.len > pem_bytes_max) return error.SslCertificateTooLarge;
        return text;
    }
    if (cursor + 1 != info_bytes.len) return error.InvalidInfoEncoding;
    return null;
}

fn scan_string(bytes: []const u8, cursor: *usize) ![]const u8 {
    const digits_max = 10;
    var index = cursor.*;
    var length: u64 = 0;
    var digits: u32 = 0;
    while (index < bytes.len and bytes[index] != ':') : (index += 1) {
        if (!std.ascii.isDigit(bytes[index]) or digits == digits_max)
            return error.InvalidInfoEncoding;
        length = length * 10 + (bytes[index] - '0');
        digits += 1;
    }
    if (digits == 0 or index >= bytes.len) return error.InvalidInfoEncoding;
    index += 1;
    if (length > bytes.len - index) return error.InvalidInfoEncoding;
    cursor.* = index + @as(usize, @intCast(length));
    return bytes[index..cursor.*];
}

fn skip_value(bytes: []const u8, cursor: *usize) !void {
    var depth: u32 = 0;
    while (true) {
        if (cursor.* >= bytes.len) return error.InvalidInfoEncoding;
        switch (bytes[cursor.*]) {
            'd', 'l' => {
                if (depth == bencode.depth_max) return error.NestingTooDeep;
                depth += 1;
                cursor.* += 1;
            },
            'e' => {
                if (depth == 0) return error.InvalidInfoEncoding;
                depth -= 1;
                cursor.* += 1;
            },
            'i' => {
                const end = std.mem.indexOfScalarPos(u8, bytes, cursor.*, 'e') orelse
                    return error.InvalidInfoEncoding;
                cursor.* = end + 1;
            },
            else => _ = try scan_string(bytes, cursor),
        }
        if (depth == 0) return;
    }
}

pub const Roots = struct {
    bytes: [root_bytes_max]u8 = undefined,
    spans: [roots_max]chain.Span = undefined,
    len: u8 = 0,
    bytes_len: u32 = 0,

    pub fn certificates(self: *const Roots) chain.Certificates {
        return .{ .bytes = self.bytes[0..self.bytes_len], .spans = self.spans[0..self.len] };
    }
};

pub fn decode_roots(pem_text: []const u8, roots: *Roots) !chain.Certificates {
    if (pem_text.len > pem_bytes_max) return error.SslCertificateTooLarge;
    const decoded = pem.decode(.{
        .source = pem_text,
        .output = &roots.bytes,
        .spans = &roots.spans,
    }) catch |err| return switch (err) {
        error.TooManyCertificates, error.BufferTooSmall => error.SslCertificateTooLarge,
        else => error.SslCertificateInvalid,
    };
    for (decoded.spans) |span| {
        const parsed = certificate.parse_anchor(decoded.bytes[span.start..span.end]) catch
            return error.SslCertificateInvalid;
        if (!parsed.is_ca) return error.SslCertificateInvalid;
    }
    roots.len = @intCast(decoded.spans.len);
    roots.bytes_len = @intCast(decoded.bytes.len);
    return roots.certificates();
}

pub fn encode_pem(der: []const u8, output: []u8) ![]const u8 {
    const begin = "-----BEGIN CERTIFICATE-----\n";
    const end = "-----END CERTIFICATE-----\n";
    const encoder = std.base64.standard.Encoder;
    const encoded_len = encoder.calcSize(der.len);
    const lines = (encoded_len + 63) / 64;
    if (output.len < begin.len + encoded_len + lines + end.len) return error.BufferTooSmall;
    var writer: std.Io.Writer = .fixed(output);
    writer.writeAll(begin) catch return error.BufferTooSmall;
    var offset: usize = 0;
    while (offset < der.len) {
        const count = @min(der.len - offset, 48);
        var line: [64]u8 = undefined;
        writer.writeAll(encoder.encode(&line, der[offset..][0..count])) catch
            return error.BufferTooSmall;
        writer.writeByte('\n') catch return error.BufferTooSmall;
        offset += count;
    }
    writer.writeAll(end) catch return error.BufferTooSmall;
    return writer.buffered();
}

const factory = @import("../crypto/testing/certificates.zig");

fn test_root(output: []u8) ![]const u8 {
    return factory.create(.{
        .subject = "torrent root",
        .issuer = "torrent root",
        .subject_seed = @splat(1),
        .issuer_seed = @splat(1),
        .is_ca = true,
        .key_usage = 32,
    }, output);
}

test "SSL torrent: ssl-cert is extracted from info dictionary bytes and decoded" {
    var der: [factory.bytes_max]u8 = undefined;
    const root = try test_root(&der);
    var pem_bytes: [8192]u8 = undefined;
    const text = try encode_pem(root, &pem_bytes);
    var info: [16384]u8 = undefined;
    const encoded = try std.fmt.bufPrint(
        &info,
        "d6:lengthi1e4:name4:test12:piece lengthi16384e6:pieces20:{s}8:ssl-cert{d}:{s}e",
        .{ "aaaaaaaaaaaaaaaaaaaa", text.len, text },
    );
    var nodes: [32]bencode.Node = undefined;
    const extracted = (try extract(encoded, &nodes)).?;
    try std.testing.expectEqualStrings(text, extracted);
    const offset = encoded.len - 1 - text.len;
    try std.testing.expectEqual(@intFromPtr(encoded.ptr) + offset, @intFromPtr(extracted.ptr));
    const roots = try std.testing.allocator.create(Roots);
    defer std.testing.allocator.destroy(roots);
    in_place.assign_defaults(@TypeOf(roots.*), roots);
    const decoded = try decode_roots(extracted, roots);
    try std.testing.expectEqual(@as(usize, 1), decoded.spans.len);
    try std.testing.expectEqualSlices(u8, root, decoded.bytes);
}

test "SSL torrent: scan finds ssl-cert past nested values without a node buffer" {
    const info = "d5:filesld6:lengthi1e4:pathl1:aeee4:name1:x8:ssl-cert4:roote";
    try std.testing.expectEqualStrings("root", (try scan(info)).?);
    try std.testing.expect((try scan("d4:listli1ee4:name4:teste")) == null);
    try std.testing.expect((try scan("de")) == null);
    try std.testing.expectError(error.SslCertificateNotString, scan("d8:ssl-certi1ee"));
    try std.testing.expectError(error.SslCertificateInvalid, scan("d8:ssl-cert0:e"));
    try std.testing.expectError(error.InfoNotDictionary, scan("li1ee"));
    try std.testing.expectError(error.InvalidInfoEncoding, scan("d8:ssl-cert"));
    try std.testing.expectError(error.InvalidInfoEncoding, scan("d4:name9:xe"));
    try std.testing.expectError(error.InvalidInfoEncoding, scan("d4:namel1:x"));
    try std.testing.expectError(error.InvalidInfoEncoding, scan("d4:name99999999999:xe"));
    try std.testing.expectError(error.InvalidInfoEncoding, scan("d4:namei1e"));
    var deep: [2 * bencode.depth_max + 16]u8 = undefined;
    @memcpy(deep[0..7], "d4:name");
    @memset(deep[7 .. 7 + bencode.depth_max + 1], 'l');
    try std.testing.expectError(
        error.NestingTooDeep,
        scan(deep[0 .. 7 + bencode.depth_max + 1]),
    );
}

test "SSL torrent: absent wrong type and hostile ssl-cert values reject explicitly" {
    var nodes: [32]bencode.Node = undefined;
    try std.testing.expect((try extract("d4:name4:teste", &nodes)) == null);
    try std.testing.expectError(error.SslCertificateNotString, extract("d8:ssl-certi1ee", &nodes));
    try std.testing.expectError(error.SslCertificateInvalid, extract("d8:ssl-cert0:e", &nodes));
    try std.testing.expectError(error.InfoNotDictionary, extract("li1ee", &nodes));
    try std.testing.expectError(error.UnexpectedEof, extract("d8:ssl-cert", &nodes));
    const roots = try std.testing.allocator.create(Roots);
    defer std.testing.allocator.destroy(roots);
    in_place.assign_defaults(@TypeOf(roots.*), roots);
    try std.testing.expectError(error.SslCertificateInvalid, decode_roots("garbage", roots));
    var der: [factory.bytes_max]u8 = undefined;
    const leaf = try factory.create(.{
        .subject = "peer",
        .issuer = "torrent root",
        .subject_seed = @splat(2),
        .issuer_seed = @splat(1),
    }, &der);
    var pem_bytes: [8192]u8 = undefined;
    const text = try encode_pem(leaf, &pem_bytes);
    try std.testing.expectError(error.SslCertificateInvalid, decode_roots(text, roots));
    try std.testing.expectError(error.BufferTooSmall, encode_pem(leaf, pem_bytes[0..10]));
}
