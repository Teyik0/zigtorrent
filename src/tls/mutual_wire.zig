const std = @import("std");
const wire = @import("handshake.zig");

pub const server_name_bytes_max = 253;
pub const extensions_max = 64;
pub const scheme_ed25519: u16 = 0x0807;
pub const scheme_ecdsa_p256_sha256: u16 = 0x0403;
pub const group_x25519: u16 = 0x001d;
pub const group_secp256r1: u16 = 0x0017;
pub const key_share_bytes_max = 65;
pub const cookie_bytes_max = 255;
pub const message_hash_kind: u8 = 254;
pub const suite_aes_128_gcm_sha256: u16 = 0x1301;
pub const version_tls13: u16 = 0x0304;
pub const kind_client_hello: u8 = 1;
pub const kind_server_hello: u8 = 2;
pub const kind_encrypted_extensions: u8 = 8;
pub const kind_certificate: u8 = 11;
pub const kind_certificate_request: u8 = 13;
pub const kind_certificate_verify: u8 = 15;
pub const kind_finished: u8 = 20;

pub const Reader = struct {
    bytes: []const u8,
    offset: usize = 0,

    pub fn take(self: *Reader, count: usize) ![]const u8 {
        if (count > self.bytes.len - self.offset) return error.TlsInvalidHandshake;
        const result = self.bytes[self.offset..][0..count];
        self.offset += count;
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
        if (self.offset != self.bytes.len) return error.TlsInvalidHandshake;
    }

    fn done(self: Reader) bool {
        return self.offset == self.bytes.len;
    }
};

const Extensions = struct {
    reader: Reader,
    seen: [extensions_max]u16 = undefined,
    count: usize = 0,

    fn next(self: *Extensions) !?struct { id: u16, bytes: []const u8 } {
        if (self.reader.done()) return null;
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

pub const Builder = struct {
    writer: std.Io.Writer,

    pub fn begin(output: []u8, kind: u8) !Builder {
        if (output.len < 4) return error.BufferTooSmall;
        output[0] = kind;
        var writer: std.Io.Writer = .fixed(output);
        writer.end = 4;
        return .{ .writer = writer };
    }

    pub fn bytes(self: *Builder, value: []const u8) !void {
        self.writer.writeAll(value) catch return error.BufferTooSmall;
    }

    pub fn int(self: *Builder, comptime T: type, value: T) !void {
        var encoded: [@divExact(@typeInfo(T).int.bits, 8)]u8 = undefined;
        std.mem.writeInt(T, &encoded, value, .big);
        try self.bytes(&encoded);
    }

    pub fn reserve(self: *Builder, comptime T: type) !usize {
        const offset = self.writer.end;
        try self.int(T, 0);
        return offset;
    }

    pub fn patch(self: *Builder, comptime T: type, offset: usize) !void {
        const width = @divExact(@typeInfo(T).int.bits, 8);
        const length = self.writer.end - offset - width;
        if (length > std.math.maxInt(T)) return error.BufferTooSmall;
        std.mem.writeInt(T, self.writer.buffer[offset..][0..width], @intCast(length), .big);
    }

    pub fn finish(self: *Builder) ![]const u8 {
        const length = self.writer.end - 4;
        if (length > std.math.maxInt(u24)) return error.BufferTooSmall;
        std.mem.writeInt(u24, self.writer.buffer[1..4], @intCast(length), .big);
        return self.writer.buffer[0..self.writer.end];
    }
};

pub const Group = enum(u16) {
    x25519 = group_x25519,
    secp256r1 = group_secp256r1,

    pub fn share_bytes(self: Group) usize {
        return switch (self) {
            .x25519 => 32,
            .secp256r1 => 65,
        };
    }

    pub fn from_code(code: u16) ?Group {
        return switch (code) {
            group_x25519 => .x25519,
            group_secp256r1 => .secp256r1,
            else => null,
        };
    }
};

pub const groups_default = [_]Group{ .x25519, .secp256r1 };

pub const KeyShare = struct {
    group: Group,
    bytes: [key_share_bytes_max]u8 = undefined,
    len: u8 = 0,

    pub fn init(group: Group, key_bytes: []const u8) !KeyShare {
        if (key_bytes.len != group.share_bytes()) return error.TlsInvalidHandshake;
        if (group == .secp256r1 and key_bytes[0] != 4) return error.TlsInvalidHandshake;
        var result: KeyShare = .{ .group = group, .len = @intCast(key_bytes.len) };
        @memcpy(result.bytes[0..key_bytes.len], key_bytes);
        return result;
    }

    pub fn key(self: *const KeyShare) []const u8 {
        return self.bytes[0..self.len];
    }
};

pub const ClientHelloOptions = struct {
    server_name: []const u8,
    random: [32]u8,
    session_id: [32]u8,
    share: KeyShare,
    cookie: []const u8 = &.{},
};

pub fn validate_server_name(name: []const u8) !void {
    if (name.len == 0 or name.len > server_name_bytes_max) return error.InvalidHostName;
    for (name) |byte| {
        if (!std.ascii.isAlphanumeric(byte) and byte != '-' and byte != '.') {
            return error.InvalidHostName;
        }
    }
}

pub fn client_hello(options: ClientHelloOptions, output: []u8) ![]const u8 {
    try validate_server_name(options.server_name);
    if (options.cookie.len > cookie_bytes_max) return error.TlsInvalidHandshake;
    var builder = try Builder.begin(output, kind_client_hello);
    try builder.int(u16, 0x0303);
    try builder.bytes(&options.random);
    try builder.int(u8, 32);
    try builder.bytes(&options.session_id);
    try builder.bytes("\x00\x02\x13\x01\x01\x00");
    const extensions = try builder.reserve(u16);
    try builder.int(u16, 0);
    try builder.int(u16, @intCast(options.server_name.len + 5));
    try builder.int(u16, @intCast(options.server_name.len + 3));
    try builder.int(u8, 0);
    try builder.int(u16, @intCast(options.server_name.len));
    try builder.bytes(options.server_name);
    try builder.bytes("\x00\x2b\x00\x03\x02\x03\x04\x00\x0a\x00\x06\x00\x04\x00\x1d\x00\x17");
    try scheme_extension(&builder, 13, &wire.authentication_schemes);
    try scheme_extension(&builder, 50, &wire.certificate_schemes);
    if (options.cookie.len != 0) {
        try builder.int(u16, 44);
        try builder.int(u16, @intCast(options.cookie.len + 2));
        try builder.int(u16, @intCast(options.cookie.len));
        try builder.bytes(options.cookie);
    }
    const share = options.share.key();
    try builder.int(u16, 51);
    try builder.int(u16, @intCast(share.len + 6));
    try builder.int(u16, @intCast(share.len + 4));
    try builder.int(u16, @backingInt(options.share.group));
    try builder.int(u16, @intCast(share.len));
    try builder.bytes(share);
    try builder.patch(u16, extensions);
    return builder.finish();
}

fn scheme_extension(builder: *Builder, id: u16, schemes: []const u16) !void {
    try builder.int(u16, id);
    try builder.int(u16, @intCast(2 + schemes.len * 2));
    try builder.int(u16, @intCast(schemes.len * 2));
    for (schemes) |scheme| try builder.int(u16, scheme);
}

pub const GroupOffer = struct { x25519: bool = false, secp256r1: bool = false };

pub const ClientHello = struct {
    session_id: [32]u8 = @splat(0),
    session_id_len: u8 = 0,
    server_name: ?[]const u8 = null,
    schemes: []const u8 = &.{},
    groups: GroupOffer = .{},
    x25519_share: ?[32]u8 = null,
    secp256r1_share: ?[65]u8 = null,

    pub fn session(self: *const ClientHello) []const u8 {
        return self.session_id[0..self.session_id_len];
    }

    pub fn offers_scheme(self: *const ClientHello, scheme: u16) bool {
        var index: usize = 0;
        while (index + 2 <= self.schemes.len) : (index += 2) {
            if (std.mem.readInt(u16, self.schemes[index..][0..2], .big) == scheme) return true;
        }
        return false;
    }

    pub fn offers_group(self: *const ClientHello, group: Group) bool {
        return switch (group) {
            .x25519 => self.groups.x25519,
            .secp256r1 => self.groups.secp256r1,
        };
    }

    pub fn share(self: *const ClientHello, group: Group) ?[]const u8 {
        if (!self.offers_group(group)) return null;
        return switch (group) {
            .x25519 => if (self.x25519_share) |*value| value else null,
            .secp256r1 => if (self.secp256r1_share) |*value| value else null,
        };
    }
};

pub const GroupChoice = struct { group: Group, retry: bool };

pub fn choose_group(hello: *const ClientHello, preference: []const Group) !GroupChoice {
    for (preference) |group| {
        if (hello.share(group) != null) return .{ .group = group, .retry = false };
    }
    for (preference) |group| {
        if (hello.offers_group(group)) return .{ .group = group, .retry = true };
    }
    return error.TlsUnsupportedNegotiation;
}

const Offer = struct { version: bool = false };

pub fn parse_client_hello(body: []const u8) !ClientHello {
    var reader: Reader = .{ .bytes = body };
    if (try reader.number(u16) != 0x0303) return error.TlsUnsupportedVersion;
    _ = try reader.take(32);
    var result: ClientHello = .{};
    const session = try reader.vector(u8);
    if (session.len > 32) return error.TlsInvalidHandshake;
    @memcpy(result.session_id[0..session.len], session);
    result.session_id_len = @intCast(session.len);
    if (!contains_u16(try reader.vector(u16), suite_aes_128_gcm_sha256)) {
        return error.TlsUnsupportedNegotiation;
    }
    if (!std.mem.eql(u8, try reader.vector(u8), "\x00")) return error.TlsInvalidHandshake;
    if (reader.done()) return error.TlsUnsupportedVersion;
    var extensions: Extensions = .{ .reader = .{ .bytes = try reader.vector(u16) } };
    try reader.finish();
    var offer: Offer = .{};
    while (try extensions.next()) |extension| {
        try client_extension(&result, &offer, extension.id, extension.bytes);
    }
    if (!offer.version) return error.TlsUnsupportedVersion;
    if (!result.groups.x25519 and !result.groups.secp256r1) {
        return error.TlsUnsupportedNegotiation;
    }
    if (result.schemes.len == 0) return error.TlsUnsupportedNegotiation;
    return result;
}

fn client_extension(result: *ClientHello, offer: *Offer, id: u16, bytes: []const u8) !void {
    var reader: Reader = .{ .bytes = bytes };
    switch (id) {
        0 => result.server_name = try parse_server_name(&reader),
        10 => {
            const groups = try even_vector(&reader, u16);
            result.groups.x25519 = contains_u16(groups, group_x25519);
            result.groups.secp256r1 = contains_u16(groups, group_secp256r1);
        },
        13 => result.schemes = try even_vector(&reader, u16),
        43 => offer.version = contains_u16(try even_vector(&reader, u8), version_tls13),
        51 => try parse_client_shares(result, try reader.vector(u16)),
        else => return,
    }
    try reader.finish();
}

fn even_vector(reader: *Reader, comptime T: type) ![]const u8 {
    const values = try reader.vector(T);
    if (values.len == 0 or values.len % 2 != 0) return error.TlsInvalidHandshake;
    return values;
}

fn parse_server_name(reader: *Reader) ![]const u8 {
    var list: Reader = .{ .bytes = try reader.vector(u16) };
    if (try list.number(u8) != 0) return error.TlsInvalidHandshake;
    const name = try list.vector(u16);
    validate_server_name(name) catch return error.TlsInvalidHandshake;
    try list.finish();
    return name;
}

fn parse_client_shares(result: *ClientHello, entries: []const u8) !void {
    var reader: Reader = .{ .bytes = entries };
    while (!reader.done()) {
        const code = try reader.number(u16);
        const key = try reader.vector(u16);
        if (key.len == 0) return error.TlsInvalidHandshake;
        const group = Group.from_code(code) orelse continue;
        const share = try KeyShare.init(group, key);
        switch (group) {
            .x25519 => {
                if (result.x25519_share != null) return error.TlsInvalidHandshake;
                result.x25519_share = share.bytes[0..32].*;
            },
            .secp256r1 => {
                if (result.secp256r1_share != null) return error.TlsInvalidHandshake;
                result.secp256r1_share = share.bytes[0..65].*;
            },
        }
    }
}

fn contains_u16(values: []const u8, wanted: u16) bool {
    var index: usize = 0;
    while (index + 2 <= values.len) : (index += 2) {
        if (std.mem.readInt(u16, values[index..][0..2], .big) == wanted) return true;
    }
    return false;
}

pub const ServerHelloOptions = struct {
    random: [32]u8,
    session_id: []const u8,
    share: KeyShare,
};

pub fn server_hello(options: ServerHelloOptions, output: []u8) ![]const u8 {
    if (options.session_id.len > 32) return error.TlsInvalidHandshake;
    var builder = try Builder.begin(output, kind_server_hello);
    try builder.int(u16, 0x0303);
    try builder.bytes(&options.random);
    try builder.int(u8, @intCast(options.session_id.len));
    try builder.bytes(options.session_id);
    try builder.bytes("\x13\x01\x00");
    const extensions = try builder.reserve(u16);
    try builder.bytes("\x00\x2b\x00\x02\x03\x04");
    const share = options.share.key();
    try builder.int(u16, 51);
    try builder.int(u16, @intCast(share.len + 4));
    try builder.int(u16, @backingInt(options.share.group));
    try builder.int(u16, @intCast(share.len));
    try builder.bytes(share);
    try builder.patch(u16, extensions);
    return builder.finish();
}

pub const RetryOptions = struct { session_id: []const u8, group: Group };

pub fn retry_request(options: RetryOptions, output: []u8) ![]const u8 {
    if (options.session_id.len > 32) return error.TlsInvalidHandshake;
    var builder = try Builder.begin(output, kind_server_hello);
    try builder.int(u16, 0x0303);
    try builder.bytes(&wire.retry_random);
    try builder.int(u8, @intCast(options.session_id.len));
    try builder.bytes(options.session_id);
    try builder.bytes("\x13\x01\x00\x00\x0c\x00\x2b\x00\x02\x03\x04\x00\x33\x00\x02");
    try builder.int(u16, @backingInt(options.group));
    return builder.finish();
}

pub const ServerReply = union(enum) {
    hello: KeyShare,
    retry: struct { group: Group, cookie: []const u8 },
};

pub fn parse_server_hello(body: []const u8, expected_session: [32]u8) !ServerReply {
    var reader: Reader = .{ .bytes = body };
    if (try reader.number(u16) != 0x0303) return error.TlsInvalidHandshake;
    const retry = std.mem.eql(u8, try reader.take(32), &wire.retry_random);
    if (!std.mem.eql(u8, try reader.vector(u8), &expected_session)) {
        return error.TlsInvalidHandshake;
    }
    if (try reader.number(u16) != suite_aes_128_gcm_sha256 or try reader.number(u8) != 0) {
        return error.TlsUnsupportedNegotiation;
    }
    var extensions: Extensions = .{ .reader = .{ .bytes = try reader.vector(u16) } };
    try reader.finish();
    var version = false;
    var share: ?KeyShare = null;
    var selected: ?Group = null;
    var cookie: []const u8 = &.{};
    while (try extensions.next()) |extension| {
        var inner: Reader = .{ .bytes = extension.bytes };
        switch (extension.id) {
            43 => version = try inner.number(u16) == version_tls13,
            44 => {
                if (!retry) return error.TlsUnsupportedNegotiation;
                cookie = try inner.vector(u16);
                if (cookie.len == 0 or cookie.len > cookie_bytes_max) {
                    return error.TlsInvalidHandshake;
                }
            },
            51 => {
                const group = Group.from_code(try inner.number(u16)) orelse
                    return error.TlsUnsupportedNegotiation;
                if (retry) {
                    selected = group;
                } else {
                    share = try KeyShare.init(group, try inner.vector(u16));
                }
            },
            else => return error.TlsUnsupportedNegotiation,
        }
        try inner.finish();
    }
    if (!version) return error.TlsUnsupportedNegotiation;
    if (retry) {
        const group = selected orelse return error.TlsInvalidHandshake;
        return .{ .retry = .{ .group = group, .cookie = cookie } };
    }
    return .{ .hello = share orelse return error.TlsInvalidHandshake };
}

pub fn encrypted_extensions(server_name_acknowledged: bool, output: []u8) ![]const u8 {
    var builder = try Builder.begin(output, kind_encrypted_extensions);
    if (server_name_acknowledged) {
        try builder.bytes("\x00\x04\x00\x00\x00\x00");
    } else try builder.bytes("\x00\x00");
    return builder.finish();
}

pub fn certificate_request(output: []u8) ![]const u8 {
    var builder = try Builder.begin(output, kind_certificate_request);
    try builder.int(u8, 0);
    const extensions = try builder.reserve(u16);
    try scheme_extension(&builder, 13, &wire.authentication_schemes);
    try builder.patch(u16, extensions);
    return builder.finish();
}

pub fn parse_certificate_request(body: []const u8, scheme: ?u16) !void {
    var reader: Reader = .{ .bytes = body };
    if ((try reader.vector(u8)).len != 0) return error.TlsInvalidHandshake;
    var extensions: Extensions = .{ .reader = .{ .bytes = try reader.vector(u16) } };
    try reader.finish();
    var schemes: ?[]const u8 = null;
    while (try extensions.next()) |extension| {
        if (extension.id != 13) continue;
        var inner: Reader = .{ .bytes = extension.bytes };
        schemes = try even_vector(&inner, u16);
        try inner.finish();
    }
    const offered = schemes orelse return error.TlsInvalidHandshake;
    if (scheme) |wanted| {
        if (!contains_u16(offered, wanted)) return error.TlsUnsupportedNegotiation;
    }
}

pub fn certificate(chain_der: []const []const u8, output: []u8) ![]const u8 {
    var builder = try Builder.begin(output, kind_certificate);
    try builder.int(u8, 0);
    const list = try builder.reserve(u24);
    for (chain_der) |der| {
        if (der.len == 0 or der.len > std.math.maxInt(u24)) return error.CertificateInputTooLarge;
        try builder.int(u24, @intCast(der.len));
        try builder.bytes(der);
        try builder.int(u16, 0);
    }
    try builder.patch(u24, list);
    return builder.finish();
}

pub fn certificate_verify(scheme: u16, signature: []const u8, output: []u8) ![]const u8 {
    if (signature.len == 0 or signature.len > wire.signature_bytes_max) {
        return error.TlsInvalidHandshake;
    }
    var builder = try Builder.begin(output, kind_certificate_verify);
    try builder.int(u16, scheme);
    try builder.int(u16, @intCast(signature.len));
    try builder.bytes(signature);
    return builder.finish();
}

pub fn certificate_list_empty(body: []const u8) !bool {
    var reader: Reader = .{ .bytes = body };
    _ = try reader.vector(u8);
    const list = try reader.vector(u24);
    try reader.finish();
    return list.len == 0;
}

pub fn signed_content(comptime server: bool, transcript_hash: [32]u8) [130]u8 {
    const spaces: [64]u8 = @splat(32);
    const label = if (server)
        "TLS 1.3, server CertificateVerify"
    else
        "TLS 1.3, client CertificateVerify";
    return (spaces ++ label ++ "\x00").* ++ transcript_hash;
}

fn test_share(group: Group, fill: u8) !KeyShare {
    var bytes: [key_share_bytes_max]u8 = @splat(fill);
    bytes[0] = if (group == .secp256r1) 4 else fill;
    return KeyShare.init(group, bytes[0..group.share_bytes()]);
}

test "TLS mutual wire: ClientHello round trips through the server parser" {
    var output: [1024]u8 = undefined;
    const hello = try client_hello(.{
        .server_name = "0123456789abcdef0123456789abcdef01234567",
        .random = @splat(1),
        .session_id = @splat(2),
        .share = try test_share(.x25519, 3),
    }, &output);
    try std.testing.expectEqual(hello.len - 4, std.mem.readInt(u24, hello[1..4], .big));
    const parsed = try parse_client_hello(hello[4..]);
    try std.testing.expectEqualStrings(
        "0123456789abcdef0123456789abcdef01234567",
        parsed.server_name.?,
    );
    try std.testing.expectEqualSlices(u8, &@as([32]u8, @splat(3)), parsed.share(.x25519).?);
    try std.testing.expect(parsed.share(.secp256r1) == null);
    try std.testing.expect(parsed.offers_group(.secp256r1));
    try std.testing.expectEqualSlices(u8, &@as([32]u8, @splat(2)), parsed.session());
    try std.testing.expect(parsed.offers_scheme(scheme_ed25519));
    try std.testing.expect(parsed.offers_scheme(scheme_ecdsa_p256_sha256));
    for (0..hello.len - 4) |length| {
        if (parse_client_hello(hello[4..][0..length])) |_| {
            return error.TestUnexpectedResult;
        } else |_| {}
    }
    try std.testing.expectError(error.InvalidHostName, client_hello(.{
        .server_name = "bad name",
        .random = @splat(1),
        .session_id = @splat(2),
        .share = try test_share(.x25519, 3),
    }, &output));
}

test "TLS mutual wire: group choice prefers a sent share and otherwise asks for a retry" {
    var output: [1024]u8 = undefined;
    const hello = try client_hello(.{
        .server_name = "peer",
        .random = @splat(1),
        .session_id = @splat(2),
        .share = try test_share(.x25519, 3),
        .cookie = "cookie",
    }, &output);
    const parsed = try parse_client_hello(hello[4..]);
    const direct = try choose_group(&parsed, &groups_default);
    try std.testing.expectEqual(GroupChoice{ .group = .x25519, .retry = false }, direct);
    const retry = try choose_group(&parsed, &.{.secp256r1});
    try std.testing.expectEqual(GroupChoice{ .group = .secp256r1, .retry = true }, retry);
    const p256 = try client_hello(.{
        .server_name = "peer",
        .random = @splat(1),
        .session_id = @splat(2),
        .share = try test_share(.secp256r1, 7),
    }, &output);
    const second = try parse_client_hello(p256[4..]);
    try std.testing.expectEqual(@as(u8, 4), second.share(.secp256r1).?[0]);
    const chosen = try choose_group(&second, &groups_default);
    try std.testing.expectEqual(GroupChoice{ .group = .secp256r1, .retry = false }, chosen);
    try std.testing.expectError(error.TlsUnsupportedNegotiation, choose_group(&second, &.{}));
}

test "TLS mutual wire: ClientHello without TLS 1.3 or a known group rejects explicitly" {
    var output: [1024]u8 = undefined;
    const hello = try client_hello(.{
        .server_name = "peer",
        .random = @splat(1),
        .session_id = @splat(2),
        .share = try test_share(.x25519, 3),
    }, &output);
    const body = output[4..hello.len];
    const version = std.mem.indexOf(u8, body, "\x00\x2b\x00\x03\x02\x03\x04").?;
    body[version + 6] = 3;
    try std.testing.expectError(error.TlsUnsupportedVersion, parse_client_hello(body));
    body[version + 6] = 4;
    const share = std.mem.indexOf(u8, body, "\x00\x33\x00\x26\x00\x24\x00\x1d").?;
    body[share + 7] = 0x17;
    try std.testing.expectError(error.TlsInvalidHandshake, parse_client_hello(body));
    body[share + 7] = 0x1d;
    const groups = std.mem.indexOf(u8, body, "\x00\x0a\x00\x06\x00\x04\x00\x1d\x00\x17").?;
    body[groups + 7] = 0x1e;
    body[groups + 9] = 0x18;
    try std.testing.expectError(error.TlsUnsupportedNegotiation, parse_client_hello(body));
    body[groups + 7] = 0x1d;
    const suite = std.mem.indexOf(u8, body, "\x00\x02\x13\x01").?;
    body[suite + 3] = 2;
    try std.testing.expectError(error.TlsUnsupportedNegotiation, parse_client_hello(body));
}

test "TLS mutual wire: ServerHello and HelloRetryRequest encode what the client parses" {
    var output: [256]u8 = undefined;
    const session: [32]u8 = @splat(5);
    inline for (.{ Group.x25519, Group.secp256r1 }) |group| {
        const hello = try server_hello(.{
            .random = @splat(4),
            .session_id = &session,
            .share = try test_share(group, 6),
        }, &output);
        const parsed = try parse_server_hello(hello[4..], session);
        try std.testing.expectEqual(group, parsed.hello.group);
        try std.testing.expectEqual(@as(u8, 6), parsed.hello.key()[1]);
        try std.testing.expectError(error.TlsInvalidHandshake, parse_server_hello(
            hello[4..],
            @splat(9),
        ));
    }
    const retry = try retry_request(.{ .session_id = &session, .group = .secp256r1 }, &output);
    const parsed = try parse_server_hello(retry[4..], session);
    try std.testing.expectEqual(Group.secp256r1, parsed.retry.group);
    try std.testing.expectEqual(@as(usize, 0), parsed.retry.cookie.len);
    for (0..retry.len - 4) |length| {
        if (parse_server_hello(retry[4..][0..length], session)) |_| {
            return error.TestUnexpectedResult;
        } else |_| {}
    }
    output[retry.len - 1] = 0x18;
    const unknown = parse_server_hello(retry[4..], session);
    try std.testing.expectError(error.TlsUnsupportedNegotiation, unknown);
    var extensions: [16]u8 = undefined;
    const acknowledged = try encrypted_extensions(true, &extensions);
    try wire.parse_encrypted_extensions_for(acknowledged[4..], .{ .server_name = true });
}

test "TLS mutual wire: CertificateRequest Certificate and CertificateVerify framing" {
    var output: [256]u8 = undefined;
    const request = try certificate_request(&output);
    try parse_certificate_request(request[4..], scheme_ed25519);
    try std.testing.expectError(
        error.TlsUnsupportedNegotiation,
        parse_certificate_request(request[4..], 0x0201),
    );
    const context = parse_certificate_request("\x01x", null);
    try std.testing.expectError(error.TlsInvalidHandshake, context);
    try std.testing.expectError(
        error.TlsInvalidHandshake,
        parse_certificate_request("\x00\x00\x00", null),
    );
    const encoded = try certificate(&.{ "abc", "de" }, &output);
    var bytes: [16]u8 = undefined;
    var spans: [2]@import("../crypto/chain.zig").Span = undefined;
    const parsed = try wire.parse_certificate(encoded[4..], &bytes, &spans);
    try std.testing.expectEqualStrings("abcde", parsed.bytes);
    try std.testing.expect(!try certificate_list_empty(encoded[4..]));
    const empty = try certificate(&.{}, &output);
    try std.testing.expect(try certificate_list_empty(empty[4..]));
    var signature: [64]u8 = @splat(9);
    const verify = try certificate_verify(scheme_ed25519, &signature, &output);
    const decoded = try wire.parse_certificate_verify(verify[4..]);
    try std.testing.expectEqual(scheme_ed25519, decoded.algorithm);
    try std.testing.expectError(error.BufferTooSmall, certificate(&.{"abc"}, output[0..6]));
}
