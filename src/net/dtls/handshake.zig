const std = @import("std");
const signatures = @import("../../crypto/signature.zig");
const identity = @import("identity.zig");
const keys = @import("keys.zig");

pub const suite: u16 = 0xc02b;
pub const signature_scheme: u16 = 0x0403;
pub const Group = enum(u16) { p256 = 23, x25519 = 29 };
pub const Reader = struct {
    bytes: []const u8,
    offset: u32 = 0,

    pub fn take(self: *Reader, length: usize) ![]const u8 {
        if (length > self.bytes.len - self.offset) return error.DtlsInvalidHandshake;
        const result = self.bytes[self.offset..][0..length];
        self.offset += @intCast(length);
        return result;
    }

    pub fn number(self: *Reader, comptime T: type) !T {
        const width = @divExact(@typeInfo(T).int.bits, 8);
        const bytes = try self.take(width);
        return std.mem.readInt(T, bytes[0..width], .big);
    }

    pub fn vector(self: *Reader, comptime T: type) ![]const u8 {
        return self.take(try self.number(T));
    }

    pub fn finish(self: Reader) !void {
        if (self.offset != self.bytes.len) return error.DtlsInvalidHandshake;
    }
};

pub fn client_hello(options: struct {
    random: [32]u8,
    cookie: []const u8,
}, output: []u8) ![]const u8 {
    if (options.cookie.len > 255) return error.DtlsCookieLimit;
    const Extension = struct { kind: u16, value: []const u8 };
    const extensions = [_]Extension{
        .{ .kind = 0xff01, .value = "\x00" },
        .{ .kind = 10, .value = "\x00\x04\x00\x1d\x00\x17" },
        .{ .kind = 11, .value = "\x01\x00" },
        .{ .kind = 13, .value = "\x00\x02\x04\x03" },
        .{ .kind = 23, .value = "" },
        .{ .kind = 16, .value = "\x00\x07\x06webrtc" },
    };
    var extension_bytes: u16 = 0;
    for (extensions) |extension| extension_bytes += @intCast(4 + extension.value.len);
    const length = 44 + options.cookie.len + extension_bytes;
    if (output.len < length) return error.BufferTooSmall;
    if (keys.overlap(options.cookie, output[0..length])) return error.DtlsAliasedBuffer;
    var writer: std.Io.Writer = .fixed(output);
    try writer.writeAll("\xfe\xfd");
    try writer.writeAll(&options.random);
    try writer.writeByte(0);
    try writer.writeByte(@intCast(options.cookie.len));
    try writer.writeAll(options.cookie);
    try writer.writeAll("\x00\x02\xc0\x2b\x01\x00");
    try write_number(&writer, u16, extension_bytes);
    for (extensions) |extension| {
        try write_number(&writer, u16, extension.kind);
        try write_number(&writer, u16, @intCast(extension.value.len));
        try writer.writeAll(extension.value);
    }
    return output[0..writer.end];
}

pub fn hello_verify(body: []const u8) ![]const u8 {
    var reader: Reader = .{ .bytes = body };
    const version = try reader.number(u16);
    if (version != 0xfefd and version != 0xfeff) return error.DtlsUnsupportedVersion;
    const cookie = try reader.vector(u8);
    if (cookie.len == 0) return error.DtlsInvalidCookie;
    try reader.finish();
    return cookie;
}

pub fn server_hello(body: []const u8) ![32]u8 {
    var reader: Reader = .{ .bytes = body };
    if (try reader.number(u16) != 0xfefd) return error.DtlsUnsupportedVersion;
    const random = (try reader.take(32))[0..32].*;
    const session = try reader.vector(u8);
    if (session.len > 32) return error.DtlsInvalidHandshake;
    if (try reader.number(u16) != suite or try reader.number(u8) != 0)
        return error.DtlsUnsupportedNegotiation;
    const bytes = try reader.vector(u16);
    try reader.finish();
    try server_extensions(bytes);
    return random;
}

fn server_extensions(bytes: []const u8) !void {
    var reader: Reader = .{ .bytes = bytes };
    var seen: [32]u16 = undefined;
    var count: usize = 0;
    var ems = false;
    while (reader.offset < reader.bytes.len) {
        if (count == seen.len) return error.DtlsExtensionLimit;
        const kind = try reader.number(u16);
        for (seen[0..count]) |previous| {
            if (previous == kind) return error.DtlsDuplicateExtension;
        }
        seen[count] = kind;
        count += 1;
        const value = try reader.vector(u16);
        switch (kind) {
            23 => {
                if (value.len != 0) return error.DtlsUnsupportedNegotiation;
                ems = true;
            },
            0xff01 => if (!std.mem.eql(u8, value, "\x00"))
                return error.DtlsRenegotiationUnsupported,
            11 => {
                var formats: Reader = .{ .bytes = value };
                const list = try formats.vector(u8);
                try formats.finish();
                if (std.mem.indexOfScalar(u8, list, 0) == null)
                    return error.DtlsUnsupportedNegotiation;
            },
            16 => if (!std.mem.eql(u8, value, "\x00\x07\x06webrtc"))
                return error.DtlsUnsupportedAlpn,
            else => return error.DtlsUnsupportedExtension,
        }
    }
    if (!ems) return error.DtlsExtendedMasterSecretRequired;
}

pub fn peer_certificate(body: []const u8, trusted: identity.Fingerprint) ![65]u8 {
    var reader: Reader = .{ .bytes = body };
    var list: Reader = .{ .bytes = try reader.vector(u24) };
    try reader.finish();
    if (list.bytes.len == 0) return error.DtlsCertificateRequired;
    const leaf = try list.vector(u24);
    const parsed = try identity.authenticate_certificate(leaf, trusted);
    if (parsed.public_key != .ecdsa_p256 or parsed.public_key.ecdsa_p256.len != 65)
        return error.DtlsUnsupportedCertificate;
    var count: usize = 1;
    while (list.offset < list.bytes.len) {
        if (count == 8) return error.DtlsCertificateLimit;
        const next = try list.vector(u24);
        if (next.len == 0 or next.len > 16384) return error.DtlsCertificateLimit;
        count += 1;
    }
    return parsed.public_key.ecdsa_p256[0..65].*;
}

pub const Exchange = struct { group: Group, public_key: []const u8 };
pub fn server_key_exchange(body: []const u8, options: struct {
    client_random: [32]u8,
    server_random: [32]u8,
    signing_key: [65]u8,
}) !Exchange {
    var reader: Reader = .{ .bytes = body };
    if (try reader.number(u8) != 3) return error.DtlsUnsupportedGroup;
    const group: Group = switch (try reader.number(u16)) {
        23 => .p256,
        29 => .x25519,
        else => return error.DtlsUnsupportedGroup,
    };
    const public = try reader.vector(u8);
    if (public.len != (if (group == .x25519) @as(usize, 32) else 65))
        return error.DtlsInvalidKeyShare;
    const params = body[0..reader.offset];
    if (try reader.number(u16) != signature_scheme) return error.DtlsUnsupportedSignature;
    const signature = try reader.vector(u16);
    if (signature.len < 8 or signature.len > 72) return error.DtlsInvalidSignature;
    try reader.finish();
    var signed: [133]u8 = undefined;
    @memcpy(signed[0..32], &options.client_random);
    @memcpy(signed[32..64], &options.server_random);
    @memcpy(signed[64..][0..params.len], params);
    try signatures.verify(.{
        .algorithm = .ecdsa_p256_sha256,
        .key = .{ .ecdsa_p256 = &options.signing_key },
        .message = signed[0 .. 64 + params.len],
        .signature = signature,
    });
    return .{ .group = group, .public_key = public };
}

pub fn certificate_request(body: []const u8) !void {
    var reader: Reader = .{ .bytes = body };
    const types = try reader.vector(u8);
    if (std.mem.indexOfScalar(u8, types, 64) == null) return error.DtlsUnsupportedCertificate;
    var algorithms: Reader = .{ .bytes = try reader.vector(u16) };
    if (algorithms.bytes.len == 0 or algorithms.bytes.len > 128)
        return error.DtlsUnsupportedSignature;
    var found = false;
    while (algorithms.offset < algorithms.bytes.len) {
        if (try algorithms.number(u16) == signature_scheme) found = true;
    }
    if (!found) return error.DtlsUnsupportedSignature;
    var authorities: Reader = .{ .bytes = try reader.vector(u16) };
    try reader.finish();
    if (authorities.bytes.len > 8192) return error.DtlsCertificateLimit;
    var count: usize = 0;
    while (authorities.offset < authorities.bytes.len) {
        if (count == 32) return error.DtlsCertificateLimit;
        if ((try authorities.vector(u16)).len == 0) return error.DtlsInvalidHandshake;
        count += 1;
    }
}

pub fn local_certificate(source: []const u8, output: []u8) ![]const u8 {
    if (source.len == 0 or source.len > identity.certificate_bytes_max)
        return error.DtlsCertificateLimit;
    if (output.len < 6 + source.len) return error.BufferTooSmall;
    if (keys.overlap(source, output[0 .. 6 + source.len])) return error.DtlsAliasedBuffer;
    std.mem.writeInt(u24, output[0..3], @intCast(source.len + 3), .big);
    std.mem.writeInt(u24, output[3..6], @intCast(source.len), .big);
    @memcpy(output[6..][0..source.len], source);
    return output[0 .. 6 + source.len];
}

pub fn write_number(writer: *std.Io.Writer, comptime T: type, value: T) !void {
    var encoded: [@divExact(@typeInfo(T).int.bits, 8)]u8 = undefined;
    std.mem.writeInt(T, &encoded, value, .big);
    try writer.writeAll(&encoded);
}

test "DTLS handshake: ClientHello cookie framing and capacity failures preserve output" {
    var output: [512]u8 = @splat(0xa5);
    const encoded = try client_hello(.{ .random = @splat(3), .cookie = "cookie" }, &output);
    var reader: Reader = .{ .bytes = encoded };
    try std.testing.expectEqual(@as(u16, 0xfefd), try reader.number(u16));
    try std.testing.expect(std.mem.allEqual(u8, try reader.take(32), 3));
    try std.testing.expectEqual(@as(usize, 0), (try reader.vector(u8)).len);
    try std.testing.expectEqualStrings("cookie", try reader.vector(u8));
    try std.testing.expectEqualSlices(u8, "\xc0\x2b", try reader.vector(u16));
    try std.testing.expectEqualSlices(u8, "\x00", try reader.vector(u8));
    _ = try reader.vector(u16);
    try reader.finish();
    @memset(&output, 0xa5);
    try std.testing.expectError(
        error.BufferTooSmall,
        client_hello(.{ .random = @splat(3), .cookie = "cookie" }, output[0..32]),
    );
    try std.testing.expectError(
        error.DtlsCookieLimit,
        client_hello(.{ .random = @splat(3), .cookie = output[0..256] }, &output),
    );
    try std.testing.expectError(
        error.DtlsAliasedBuffer,
        client_hello(.{ .random = @splat(3), .cookie = output[0..6] }, &output),
    );
    try std.testing.expect(std.mem.allEqual(u8, &output, 0xa5));
}

test "DTLS handshake: ServerHello requires EMS and rejects duplicate unsolicited and wrong ALPN" {
    const random: [32]u8 = @splat('r');
    const valid = "\xfe\xfd" ++ random ++ "\x00\xc0\x2b\x00\x00\x04\x00\x17\x00\x00";
    const parsed = try server_hello(valid);
    try std.testing.expect(std.mem.allEqual(u8, &parsed, 'r'));
    for (0..valid.len) |length| {
        if (server_hello(valid[0..length])) |_| return error.TestExpectedError else |_| {}
    }
    const prefix = "\xfe\xfd" ++ random ++ "\x00\xc0\x2b\x00";
    try std.testing.expectError(
        error.DtlsExtendedMasterSecretRequired,
        server_hello(prefix ++ "\x00\x00"),
    );
    try std.testing.expectError(
        error.DtlsDuplicateExtension,
        server_hello(prefix ++ "\x00\x08\x00\x17\x00\x00\x00\x17\x00\x00"),
    );
    try std.testing.expectError(
        error.DtlsUnsupportedExtension,
        server_hello(prefix ++ "\x00\x08\x00\x17\x00\x00\x12\x34\x00\x00"),
    );
    try std.testing.expectError(
        error.DtlsUnsupportedAlpn,
        server_hello(prefix ++ "\x00\x08\x00\x17\x00\x00\x00\x10\x00\x00"),
    );
}

test "DTLS handshake: cookie certificate request and certificate output validate every extent" {
    const verify = "\xfe\xfd\x06cookie";
    try std.testing.expectEqualStrings("cookie", try hello_verify(verify));
    for (0..verify.len) |length| {
        if (hello_verify(verify[0..length])) |_| return error.TestExpectedError else |_| {}
    }
    const request = "\x01\x40\x00\x02\x04\x03\x00\x00";
    try certificate_request(request);
    for (0..request.len) |length| {
        if (certificate_request(request[0..length])) |_| return error.TestExpectedError else |_| {}
    }
    try std.testing.expectError(
        error.DtlsUnsupportedCertificate,
        certificate_request("\x01\x01\x00\x02\x04\x03\x00\x00"),
    );
    try std.testing.expectError(
        error.DtlsUnsupportedSignature,
        certificate_request("\x01\x40\x00\x02\x04\x01\x00\x00"),
    );
    var output: [64]u8 = @splat(0xa5);
    try std.testing.expectError(error.DtlsAliasedBuffer, local_certificate(output[0..4], &output));
    try std.testing.expectError(error.BufferTooSmall, local_certificate("leaf", output[0..3]));
    try std.testing.expect(std.mem.allEqual(u8, &output, 0xa5));
}

test "DTLS handshake: fuzz hostile and structured bounded peer messages" {
    try std.testing.fuzz({}, fuzz_peer_messages, .{});
}

fn fuzz_peer_messages(_: void, smith: *std.testing.Smith) !void {
    var bytes: [512]u8 = undefined;
    for (&bytes) |*byte| byte.* = smith.value(u8);
    var length = smith.index(bytes.len + 1);
    if (smith.value(bool)) {
        const random: [32]u8 = @splat('r');
        const choices = [_][]const u8{
            "\xfe\xfd\x06cookie",
            "\xfe\xfd" ++ random ++ "\x00\xc0\x2b\x00\x00\x04\x00\x17\x00\x00",
            "\x01\x40\x00\x02\x04\x03\x00\x00",
        };
        const chosen = choices[smith.index(choices.len)];
        length = chosen.len;
        @memcpy(bytes[0..length], chosen);
        if (smith.value(bool)) bytes[smith.index(length)] ^= smith.value(u8);
    }
    const input = bytes[0..length];
    if (hello_verify(input)) |cookie| {
        try std.testing.expect(cookie.len <= 255 and cookie.len > 0);
        try std.testing.expect(@intFromPtr(cookie.ptr) >= @intFromPtr(input.ptr));
        try std.testing.expect(@intFromPtr(cookie.ptr) + cookie.len <=
            @intFromPtr(input.ptr) + input.len);
    } else |_| {}
    _ = server_hello(input) catch {};
    certificate_request(input) catch {};
}
