const std = @import("std");
const in_place = @import("../io/in_place.zig");
const chain = @import("../crypto/chain.zig");
const signatures = @import("../crypto/signature.zig");

pub const authentication_schemes = [_]u16{ 0x0807, 0x0403, 0x0503, 0x0804, 0x0805, 0x0806 };
pub const certificate_schemes = [_]u16{ 0x0807, 0x0403, 0x0503, 0x0401, 0x0501, 0x0601 };
pub const signature_bytes_max = 512;

pub const handshake_bytes_max = 132096;
pub const Message = struct { kind: u8, body: []const u8, encoded: []const u8 };
pub const Feed = struct { consumed: usize, message: ?Message };
pub const Deframer = struct {
    bytes: [handshake_bytes_max]u8 = undefined,
    length: usize = 0,
    wanted: usize = 4,
    ready: bool = false,

    pub fn feed(self: *Deframer, source: []const u8) !Feed {
        if (self.ready) return error.TlsHandshakeBusy;
        if (self.wanted > self.bytes.len) return error.TlsHandshakeTooLarge;
        var used: usize = 0;
        while (used < source.len and self.length < self.wanted) {
            const count = @min(source.len - used, self.wanted - self.length);
            @memcpy(self.bytes[self.length..][0..count], source[used..][0..count]);
            self.length += count;
            used += count;
            if (self.length == 4) {
                self.wanted = 4 + @as(usize, std.mem.readInt(u24, self.bytes[1..4], .big));
                if (self.wanted > self.bytes.len) return error.TlsHandshakeTooLarge;
            }
        }
        if (self.length != self.wanted) return .{ .consumed = used, .message = null };
        self.ready = true;
        return .{ .consumed = used, .message = .{
            .kind = self.bytes[0],
            .body = self.bytes[4..self.length],
            .encoded = self.bytes[0..self.length],
        } };
    }

    pub fn release(self: *Deframer) void {
        self.length = 0;
        self.wanted = 4;
        self.ready = false;
    }
};

const Reader = struct {
    bytes: []const u8,
    offset: usize = 0,

    fn take(self: *Reader, count: usize) ![]const u8 {
        if (count > self.bytes.len - self.offset) return error.TlsInvalidHandshake;
        const result = self.bytes[self.offset..][0..count];
        self.offset += count;
        return result;
    }

    fn number(self: *Reader, comptime T: type) !T {
        const width = @divExact(@typeInfo(T).int.bits, 8);
        const bytes = try self.take(width);
        return std.mem.readInt(T, bytes[0..width], .big);
    }

    fn vector(self: *Reader, comptime T: type) ![]const u8 {
        return self.take(try self.number(T));
    }

    fn finish(self: Reader) !void {
        if (self.offset != self.bytes.len) return error.TlsInvalidHandshake;
    }
};

pub const HelloOptions = struct {
    hostname: []const u8,
    random: [32]u8,
    session_id: [32]u8,
    public_key: [32]u8,
};

pub fn client_hello(options: HelloOptions, output: []u8) ![]const u8 {
    if (options.hostname.len == 0 or options.hostname.len > 253) return error.InvalidHostName;
    if (output.len < 4) return error.BufferTooSmall;
    var writer: std.Io.Writer = .fixed(output[4..]);
    writer.writeAll("\x03\x03") catch return error.BufferTooSmall;
    writer.writeAll(&options.random) catch return error.BufferTooSmall;
    writer.writeByte(32) catch return error.BufferTooSmall;
    writer.writeAll(&options.session_id) catch return error.BufferTooSmall;
    writer.writeAll("\x00\x02\x13\x01\x01\x00") catch return error.BufferTooSmall;
    var extensions: [512]u8 = undefined;
    var ext: std.Io.Writer = .fixed(&extensions);
    try hello_extensions(options, &ext);
    try write_number(&writer, u16, @intCast(ext.end));
    writer.writeAll(ext.buffered()) catch return error.BufferTooSmall;
    output[0] = 1;
    std.mem.writeInt(u24, output[1..4], @intCast(writer.end), .big);
    return output[0 .. 4 + writer.end];
}

fn hello_extensions(options: HelloOptions, writer: *std.Io.Writer) !void {
    if (server_name_enabled(options.hostname)) {
        _ = std.Io.net.HostName.init(options.hostname) catch return error.InvalidHostName;
        try write_number(writer, u16, 0);
        try write_number(writer, u16, @intCast(options.hostname.len + 5));
        try write_number(writer, u16, @intCast(options.hostname.len + 3));
        writer.writeByte(0) catch return error.BufferTooSmall;
        try write_number(writer, u16, @intCast(options.hostname.len));
        writer.writeAll(options.hostname) catch return error.BufferTooSmall;
    }
    writer.writeAll("\x00\x2b\x00\x03\x02\x03\x04" ++
        "\x00\x0a\x00\x04\x00\x02\x00\x1d") catch return error.BufferTooSmall;
    try signature_extension(writer, 13, &authentication_schemes);
    try signature_extension(writer, 50, &certificate_schemes);
    writer.writeAll("\x00\x10\x00\x0b\x00\x09\x08http/1.1" ++
        "\x00\x33\x00\x26\x00\x24\x00\x1d\x00\x20") catch
        return error.BufferTooSmall;
    writer.writeAll(&options.public_key) catch return error.BufferTooSmall;
}

fn signature_extension(writer: *std.Io.Writer, kind: u16, schemes: []const u16) !void {
    if (schemes.len == 0 or schemes.len > 16) return error.TlsUnsupportedNegotiation;
    try write_number(writer, u16, kind);
    try write_number(writer, u16, @intCast(2 + schemes.len * 2));
    try write_number(writer, u16, @intCast(schemes.len * 2));
    for (schemes) |scheme| try write_number(writer, u16, scheme);
}

fn write_number(writer: *std.Io.Writer, comptime T: type, value: T) !void {
    var bytes: [@divExact(@typeInfo(T).int.bits, 8)]u8 = undefined;
    std.mem.writeInt(T, &bytes, value, .big);
    writer.writeAll(&bytes) catch return error.BufferTooSmall;
}

const Extensions = struct {
    reader: Reader,
    seen: [64]u16 = undefined,
    count: usize = 0,

    fn next(self: *Extensions) !?struct { id: u16, bytes: []const u8 } {
        if (self.reader.offset == self.reader.bytes.len) return null;
        if (self.count == self.seen.len) return error.TlsHandshakeTooLarge;
        const id = try self.reader.number(u16);
        for (self.seen[0..self.count]) |old| {
            if (old == id) return error.TlsInvalidHandshake;
        }
        const bytes = try self.reader.vector(u16);
        self.seen[self.count] = id;
        self.count += 1;
        return .{ .id = id, .bytes = bytes };
    }
};

pub const ServerHello = struct { public_key: [32]u8 };
pub const retry_random = [_]u8{
    0xcf, 0x21, 0xad, 0x74, 0xe5, 0x9a, 0x61, 0x11,
    0xbe, 0x1d, 0x8c, 0x02, 0x1e, 0x65, 0xb8, 0x91,
    0xc2, 0xa2, 0x11, 0x16, 0x7a, 0xbb, 0x8c, 0x5e,
    0x07, 0x9e, 0x09, 0xe2, 0xc8, 0xa8, 0x33, 0x9c,
};

pub fn parse_server_hello(body: []const u8, expected_session: [32]u8) !ServerHello {
    var reader: Reader = .{ .bytes = body };
    if (try reader.number(u16) != 0x0303) return error.TlsInvalidHandshake;
    if (std.mem.eql(u8, try reader.take(32), &retry_random)) return error.TlsRetryUnsupported;
    if (!std.mem.eql(u8, try reader.vector(u8), &expected_session)) {
        return error.TlsInvalidHandshake;
    }
    if (try reader.number(u16) != 0x1301 or try reader.number(u8) != 0) {
        return error.TlsUnsupportedNegotiation;
    }
    var extensions: Extensions = .{ .reader = .{ .bytes = try reader.vector(u16) } };
    try reader.finish();
    var version = false;
    var key: ?[32]u8 = null;
    while (try extensions.next()) |extension| switch (extension.id) {
        43 => {
            if (!std.mem.eql(u8, extension.bytes, "\x03\x04")) {
                return error.TlsUnsupportedNegotiation;
            }
            version = true;
        },
        51 => {
            var share: Reader = .{ .bytes = extension.bytes };
            if (try share.number(u16) != 29) return error.TlsUnsupportedNegotiation;
            const bytes = try share.vector(u16);
            if (bytes.len != 32) return error.TlsInvalidHandshake;
            key = bytes[0..32].*;
            try share.finish();
        },
        else => return error.TlsUnsupportedNegotiation,
    };
    if (!version or key == null) return error.TlsInvalidHandshake;
    return .{ .public_key = key.? };
}

pub fn server_name_enabled(hostname: []const u8) bool {
    if (std.Io.net.Ip4Address.parse(hostname, 0)) |_| return false else |_| {}
    if (std.Io.net.Ip6Address.parse(hostname, 0)) |_| return false else |_| {}
    return true;
}

pub const EncryptedOptions = struct { server_name: bool = true };

pub fn parse_encrypted_extensions(body: []const u8) !void {
    return parse_encrypted_extensions_for(body, .{});
}

pub fn parse_encrypted_extensions_for(body: []const u8, options: EncryptedOptions) !void {
    var reader: Reader = .{ .bytes = body };
    var extensions: Extensions = .{ .reader = .{ .bytes = try reader.vector(u16) } };
    try reader.finish();
    while (try extensions.next()) |extension| switch (extension.id) {
        0 => {
            if (!options.server_name or extension.bytes.len != 0) {
                return error.TlsInvalidHandshake;
            }
        },
        16 => if (!std.mem.eql(u8, extension.bytes, "\x00\x09\x08http/1.1")) {
            return error.TlsUnsupportedNegotiation;
        },
        10 => {
            var groups: Reader = .{ .bytes = extension.bytes };
            const values = try groups.vector(u16);
            if (values.len == 0 or values.len % 2 != 0) return error.TlsInvalidHandshake;
            try groups.finish();
        },
        else => return error.TlsUnsupportedNegotiation,
    };
}

pub fn parse_certificate(body: []const u8, output: []u8, spans: []chain.Span) !chain.Certificates {
    var reader: Reader = .{ .bytes = body };
    if ((try reader.vector(u8)).len != 0) return error.TlsInvalidHandshake;
    var list: Reader = .{ .bytes = try reader.vector(u24) };
    try reader.finish();
    var count: usize = 0;
    var used: usize = 0;
    while (list.offset != list.bytes.len) {
        if (count == chain.chain_max or count == spans.len) return error.TooManyCertificates;
        const bytes = try list.vector(u24);
        if (bytes.len == 0 or bytes.len > chain.certificate_bytes_max) {
            return error.CertificateInputTooLarge;
        }
        var extensions: Extensions = .{ .reader = .{ .bytes = try list.vector(u16) } };
        if (try extensions.next() != null) return error.TlsUnsupportedNegotiation;
        if (bytes.len > output.len - used) return error.BufferTooSmall;
        @memcpy(output[used..][0..bytes.len], bytes);
        spans[count] = .{ .start = @intCast(used), .end = @intCast(used + bytes.len) };
        used += bytes.len;
        count += 1;
    }
    if (count == 0) return error.CertificateChainEmpty;
    return .{ .bytes = output[0..used], .spans = spans[0..count] };
}

pub const Signature = struct { algorithm: u16, signature: []const u8 };
pub fn parse_certificate_verify(body: []const u8) !Signature {
    var reader: Reader = .{ .bytes = body };
    const algorithm = try reader.number(u16);
    if (std.mem.indexOfScalar(u16, &authentication_schemes, algorithm) == null)
        return error.TlsUnsupportedNegotiation;
    const bytes = try reader.vector(u16);
    if (!signature_length_valid(algorithm, bytes.len)) return error.TlsInvalidHandshake;
    try reader.finish();
    return .{ .algorithm = algorithm, .signature = bytes };
}

fn signature_length_valid(algorithm: u16, length: usize) bool {
    return switch (algorithm) {
        0x0807 => length == 64,
        0x0403 => length >= 8 and length <= 72,
        0x0503 => length >= 8 and length <= 104,
        0x0804, 0x0805, 0x0806 => length == 256 or length == 384 or length == 512,
        else => false,
    };
}

pub fn signature_algorithm(algorithm: u16, key: signatures.Key) !signatures.Algorithm {
    return switch (algorithm) {
        0x0807 => if (key == .ed25519) .ed25519 else error.TlsUnsupportedNegotiation,
        0x0403 => if (key == .ecdsa_p256) .ecdsa_p256_sha256 else error.TlsUnsupportedNegotiation,
        0x0503 => if (key == .ecdsa_p384) .ecdsa_p384_sha384 else error.TlsUnsupportedNegotiation,
        0x0804 => if (key == .rsa) .rsa_pss_rsae_sha256 else error.TlsUnsupportedNegotiation,
        0x0805 => if (key == .rsa) .rsa_pss_rsae_sha384 else error.TlsUnsupportedNegotiation,
        0x0806 => if (key == .rsa) .rsa_pss_rsae_sha512 else error.TlsUnsupportedNegotiation,
        else => error.TlsUnsupportedNegotiation,
    };
}

test "TLS handshake: bounded borrowed CertificateVerify and forbidden schemes" {
    var body: [signature_bytes_max + 4]u8 = @splat(0x51);
    for (authentication_schemes) |algorithm| {
        const length: u16 = switch (algorithm) {
            0x0807 => 64,
            0x0403 => 72,
            0x0503 => 104,
            else => 512,
        };
        std.mem.writeInt(u16, body[0..2], algorithm, .big);
        std.mem.writeInt(u16, body[2..4], length, .big);
        const encoded = body[0 .. 4 + length];
        const parsed = try parse_certificate_verify(encoded);
        try std.testing.expectEqual(algorithm, parsed.algorithm);
        try std.testing.expectEqual(@as(usize, length), parsed.signature.len);
        try std.testing.expectEqual(@intFromPtr(body[4..].ptr), @intFromPtr(parsed.signature.ptr));
        for (0..encoded.len) |end| {
            try std.testing.expectError(
                error.TlsInvalidHandshake,
                parse_certificate_verify(encoded[0..end]),
            );
        }
        std.mem.writeInt(u16, body[2..4], 0, .big);
        try std.testing.expectError(
            error.TlsInvalidHandshake,
            parse_certificate_verify(body[0..4]),
        );
    }
    for ([_]u16{ 0x0401, 0x0501, 0x0601, 0x0809, 0x080a, 0x080b, 0xffff }) |algorithm| {
        std.mem.writeInt(u16, body[0..2], algorithm, .big);
        try std.testing.expectError(
            error.TlsUnsupportedNegotiation,
            parse_certificate_verify(body[0..4]),
        );
    }
}

test "TLS handshake: ECDSA signing curves stay bound despite X509 crosshash support" {
    const p256: signatures.Key = .{ .ecdsa_p256 = &.{} };
    const p384: signatures.Key = .{ .ecdsa_p384 = &.{} };
    const rsa: signatures.Key = .{ .rsa = .{ .modulus = &.{}, .exponent = &.{} } };
    try std.testing.expectEqual(
        signatures.Algorithm.ecdsa_p256_sha256,
        try signature_algorithm(0x0403, p256),
    );
    try std.testing.expectEqual(
        signatures.Algorithm.ecdsa_p384_sha384,
        try signature_algorithm(0x0503, p384),
    );
    try std.testing.expectError(error.TlsUnsupportedNegotiation, signature_algorithm(0x0403, p384));
    try std.testing.expectError(error.TlsUnsupportedNegotiation, signature_algorithm(0x0503, p256));
    for ([_]u16{ 0x0804, 0x0805, 0x0806 }) |algorithm| {
        _ = try signature_algorithm(algorithm, rsa);
        try std.testing.expectError(
            error.TlsUnsupportedNegotiation,
            signature_algorithm(algorithm, p256),
        );
    }
    try std.testing.expectError(error.TlsUnsupportedNegotiation, signature_algorithm(0x0401, rsa));
}

fn expect_signature_list(source: []const u8, expected: []const u16) !void {
    var input: Reader = .{ .bytes = source };
    var list: Reader = .{ .bytes = try input.vector(u16) };
    try input.finish();
    for (expected) |scheme| try std.testing.expectEqual(scheme, try list.number(u16));
    try list.finish();
}

test "TLS handshake: ClientHello separates authentication and certificate signature extensions" {
    var output: [1024]u8 = undefined;
    const hello = try client_hello(.{
        .hostname = "tracker.example",
        .random = @splat(0),
        .session_id = @splat(1),
        .public_key = @splat(2),
    }, &output);
    var input: Reader = .{ .bytes = hello[4..] };
    _ = try input.take(34);
    _ = try input.vector(u8);
    _ = try input.vector(u16);
    _ = try input.vector(u8);
    var extensions: Extensions = .{ .reader = .{ .bytes = try input.vector(u16) } };
    try input.finish();
    var found: u2 = 0;
    while (try extensions.next()) |extension| {
        if (extension.id == 13) {
            try expect_signature_list(extension.bytes, &authentication_schemes);
            found |= 1;
        } else if (extension.id == 50) {
            try expect_signature_list(extension.bytes, &certificate_schemes);
            found |= 2;
        }
    }
    try std.testing.expectEqual(@as(u2, 3), found);
}

pub fn parse_finished(body: []const u8) ![32]u8 {
    if (body.len != 32) return error.TlsInvalidHandshake;
    return body[0..32].*;
}

pub fn encode_finished(hash: [32]u8, output: []u8) ![]const u8 {
    if (output.len < 36) return error.BufferTooSmall;
    output[0..4].* = .{ 20, 0, 0, 32 };
    output[4..36].* = hash;
    return output[0..36];
}

test "TLS handshake: fragmentation coalescing ownership and oversized poison stay bounded" {
    const decoder = try std.testing.allocator.create(Deframer);
    defer std.testing.allocator.destroy(decoder);
    in_place.assign_defaults(@TypeOf(decoder.*), decoder);
    try std.testing.expect((try decoder.feed("\x14\x00")).message == null);
    const fed = try decoder.feed("\x00\x02abtail");
    try std.testing.expectEqual(@as(usize, 4), fed.consumed);
    try std.testing.expectEqualStrings("ab", fed.message.?.body);
    try std.testing.expectError(error.TlsHandshakeBusy, decoder.feed("x"));
    decoder.release();
    try std.testing.expectError(error.TlsHandshakeTooLarge, decoder.feed("\x01\xff\xff\xff"));
    try std.testing.expectError(error.TlsHandshakeTooLarge, decoder.feed("x"));
    decoder.release();
    try std.testing.expect((try decoder.feed("\x08\x00\x00\x00")).message != null);
}

test "TLS handshake: ClientHello lengths features and Finished round trip" {
    var output: [1024]u8 = undefined;
    const hello = try client_hello(.{
        .hostname = "tracker.example",
        .random = @splat(1),
        .session_id = @splat(2),
        .public_key = @splat(3),
    }, &output);
    try std.testing.expectEqual(@as(usize, hello.len - 4), std.mem.readInt(u24, hello[1..4], .big));
    try std.testing.expect(std.mem.indexOf(u8, hello, "tracker.example") != null);
    const finished = try encode_finished(@splat(9), &output);
    try std.testing.expectEqual(@as([32]u8, @splat(9)), try parse_finished(finished[4..]));
    try std.testing.expectError(error.TlsInvalidHandshake, parse_finished(finished[5..]));
    try std.testing.expectError(error.BufferTooSmall, encode_finished(@splat(0), output[0..4]));
}

test "TLS handshake: encrypted extension and certificate vectors reject hostile structure" {
    try parse_encrypted_extensions("\x00\x00");
    try parse_encrypted_extensions("\x00\x0f\x00\x10\x00\x0b\x00\x09\x08http/1.1");
    for ([_][]const u8{
        "",                                         "\x00\x01x", "\x00\x04\x00\x2a\x00\x00",
        "\x00\x08\x00\x00\x00\x00\x00\x00\x00\x00",
    }) |source| {
        if (parse_encrypted_extensions(source)) |_| return error.TestUnexpectedResult else |_| {}
    }
    var bytes: [16]u8 = undefined;
    var spans: [1]chain.Span = undefined;
    const source = "\x00\x00\x00\x08\x00\x00\x03abc\x00\x00";
    const parsed = try parse_certificate(source, &bytes, &spans);
    try std.testing.expectEqualStrings("abc", parsed.bytes);
    try std.testing.expectEqual(@as(usize, 1), parsed.spans.len);
    try std.testing.expectError(
        error.CertificateChainEmpty,
        parse_certificate("\x00\x00\x00\x00", &bytes, &spans),
    );
}

test "TLS handshake: bounded hostile vector fuzz never exposes bytes outside its input" {
    try std.testing.fuzz({}, fuzz_messages, .{});
}

fn fuzz_messages(_: void, smith: *std.testing.Smith) !void {
    var bytes: [512]u8 = undefined;
    const length = smith.index(bytes.len + 1);
    for (bytes[0..length]) |*byte| byte.* = smith.value(u8);
    const source = bytes[0..length];
    _ = parse_server_hello(source, @splat(0)) catch {};
    parse_encrypted_extensions(source) catch {};
    _ = parse_certificate_verify(source) catch {};
    _ = parse_finished(source) catch {};
    var output: [512]u8 = undefined;
    var spans: [chain.chain_max]chain.Span = undefined;
    if (parse_certificate(source, &output, &spans)) |result| {
        try std.testing.expect(result.bytes.len <= output.len);
        try std.testing.expect(result.spans.len <= spans.len);
    } else |_| {}
}

fn test_server_hello(output: []u8) ![]u8 {
    var writer: std.Io.Writer = .fixed(output);
    try writer.writeAll("\x03\x03");
    try writer.writeAll(&@as([32]u8, @splat(1)));
    try writer.writeByte(32);
    try writer.writeAll(&@as([32]u8, @splat(2)));
    try writer.writeAll("\x13\x01\x00\x00\x2e\x00\x2b\x00\x02\x03\x04" ++
        "\x00\x33\x00\x24\x00\x1d\x00\x20");
    try writer.writeAll(&@as([32]u8, @splat(3)));
    return output[0..writer.end];
}

test "TLS handshake: ServerHello rejects every truncation retry and negotiation ambiguity" {
    var output: [256]u8 = undefined;
    const source = try test_server_hello(&output);
    const parsed = try parse_server_hello(source, @splat(2));
    try std.testing.expectEqual(@as([32]u8, @splat(3)), parsed.public_key);
    for (0..source.len) |length| {
        if (parse_server_hello(source[0..length], @splat(2))) |_| {
            return error.TestUnexpectedResult;
        } else |_| {}
    }
    for ([_]usize{ 0, 35, 67, 69, 76, 82, 85 }) |offset| {
        const before = source[offset];
        source[offset] ^= 1;
        if (parse_server_hello(source, @splat(2))) |_| {
            return error.TestUnexpectedResult;
        } else |_| {}
        source[offset] = before;
    }
    @memcpy(source[2..34], &retry_random);
    try std.testing.expectError(error.TlsRetryUnsupported, parse_server_hello(source, @splat(2)));
    _ = try test_server_hello(&output);
    @memcpy(output[118..124], output[72..78]);
    std.mem.writeInt(u16, output[70..72], 52, .big);
    try std.testing.expectError(
        error.TlsInvalidHandshake,
        parse_server_hello(output[0..124], @splat(2)),
    );
}

test "TLS handshake: unsolicited certificate extensions and IP server name acknowledgement reject" {
    try std.testing.expect(!server_name_enabled("127.0.0.1"));
    try std.testing.expect(!server_name_enabled("::1"));
    try std.testing.expect(server_name_enabled("tracker.example"));
    const acknowledgement = "\x00\x04\x00\x00\x00\x00";
    try std.testing.expectError(
        error.TlsInvalidHandshake,
        parse_encrypted_extensions_for(acknowledgement, .{ .server_name = false }),
    );
    var bytes: [16]u8 = undefined;
    var spans: [1]chain.Span = undefined;
    const source = "\x00\x00\x00\x0c\x00\x00\x03abc\x00\x04\x00\x05\x00\x00";
    try std.testing.expectError(
        error.TlsUnsupportedNegotiation,
        parse_certificate(source, &bytes, &spans),
    );
}
