const std = @import("std");
const certificate = @import("../../crypto/certificate.zig");
const signature = @import("../../crypto/signature.zig");
const der = @import("../../crypto/der.zig");
const keys = @import("keys.zig");
const Scheme = std.crypto.sign.ecdsa.EcdsaP256Sha256;
const Sha256 = std.crypto.hash.sha2.Sha256;
const algorithm = "\x30\x0a\x06\x08\x2a\x86\x48\xce\x3d\x04\x03\x02";
const name = "\x30\x15\x31\x13\x30\x11\x06\x03\x55\x04\x03\x0c\x0aZigTorrent";
const public_algorithm = "\x30\x13\x06\x07\x2a\x86\x48\xce\x3d\x02\x01" ++
    "\x06\x08\x2a\x86\x48\xce\x3d\x03\x01\x07";
pub const certificate_bytes_max = 1024;
pub const fingerprint_text_bytes = 103;

pub const Fingerprint = struct {
    hash: [32]u8,

    pub fn parse(text: []const u8) !Fingerprint {
        if (text.len < 8 or !std.ascii.eqlIgnoreCase(text[0..7], "sha-256") or text[7] != ' ')
            return error.DtlsUnsupportedFingerprint;
        if (text.len != fingerprint_text_bytes) return error.DtlsInvalidFingerprint;
        var result: Fingerprint = undefined;
        for (&result.hash, 0..) |*byte, index| {
            const offset = 8 + index * 3;
            const high = std.fmt.charToDigit(text[offset], 16) catch
                return error.DtlsInvalidFingerprint;
            const low = std.fmt.charToDigit(text[offset + 1], 16) catch
                return error.DtlsInvalidFingerprint;
            if (index != 31 and text[offset + 2] != ':') return error.DtlsInvalidFingerprint;
            byte.* = high * 16 + low;
        }
        return result;
    }

    pub fn encode(self: Fingerprint, output: []u8) ![]const u8 {
        if (output.len < fingerprint_text_bytes) return error.BufferTooSmall;
        @memcpy(output[0..8], "sha-256 ");
        const digits = "0123456789ABCDEF";
        for (self.hash, 0..) |byte, index| {
            const offset = 8 + index * 3;
            output[offset] = digits[byte >> 4];
            output[offset + 1] = digits[byte & 15];
            if (index != 31) output[offset + 2] = ':';
        }
        return output[0..fingerprint_text_bytes];
    }
};

pub const Identity = struct {
    key_pair: Scheme.KeyPair,
    certificate: [certificate_bytes_max]u8 = undefined,
    certificate_length: u16 = 0,
    fingerprint: Fingerprint = undefined,
    closed: bool = false,

    pub fn init(options: struct { private_seed: [32]u8, now_sec: u64 }) !Identity {
        if (options.now_sec < 86400 or options.now_sec > 253402300799 - 2592000)
            return error.DtlsInvalidIdentityTime;
        var result: Identity = .{
            .key_pair = try Scheme.KeyPair.generateDeterministic(options.private_seed),
        };
        errdefer result.clear();
        result.certificate_length = try build_certificate(&result, options.now_sec);
        const encoded = result.certificate[0..result.certificate_length];
        Sha256.hash(encoded, &result.fingerprint.hash, .{});
        return result;
    }

    pub fn certificate_bytes(self: *const Identity) ![]const u8 {
        if (self.closed) return error.DtlsClosed;
        return self.certificate[0..self.certificate_length];
    }

    pub fn sign_hash(self: *const Identity, hash: [32]u8, output: []u8) ![]const u8 {
        if (self.closed) return error.DtlsClosed;
        if (output.len < Scheme.Signature.der_encoded_length_max) return error.BufferTooSmall;
        if (keys.overlap(output, std.mem.asBytes(self))) return error.DtlsAliasedBuffer;
        const encoded = try self.key_pair.signPrehashed(hash, null);
        var temporary: [Scheme.Signature.der_encoded_length_max]u8 = undefined;
        const bytes = encoded.toDer(&temporary);
        @memcpy(output[0..bytes.len], bytes);
        return output[0..bytes.len];
    }

    pub fn clear(self: *Identity) void {
        std.crypto.secureZero(u8, std.mem.asBytes(&self.key_pair));
        std.crypto.secureZero(u8, &self.certificate);
        self.certificate_length = 0;
        self.fingerprint.hash = @splat(0);
        self.closed = true;
    }
};

pub fn authenticate_certificate(source: []const u8, trusted: Fingerprint) !certificate.Parsed {
    if (source.len == 0 or source.len > certificate.bytes_max) return error.DtlsCertificateLimit;
    var actual: [32]u8 = undefined;
    Sha256.hash(source, &actual, .{});
    if (!std.crypto.timing_safe.eql([32]u8, actual, trusted.hash))
        return error.DtlsFingerprintMismatch;
    return certificate.parse(source) catch |err| {
        if (err != error.InvalidCertificate and err != error.UnsupportedCertificateVersion)
            return err;
        return parse_pinned_version_one(source) catch return err;
    };
}

const ec_public_oid = "\x2a\x86\x48\xce\x3d\x02\x01";
const p256_oid = "\x2a\x86\x48\xce\x3d\x03\x01\x07";

fn next_element(source: []const u8, offset: *u32, end: u32, tag: u8) !der.Element {
    if (offset.* >= end) return error.InvalidCertificate;
    const element = try der.read(source, offset.*);
    if (element.end > end or element.tag != tag) return error.InvalidCertificate;
    offset.* = element.end;
    return element;
}

fn parse_pinned_version_one(source: []const u8) !certificate.Parsed {
    try der.validate(source);
    const outer = try der.read(source, 0);
    if (outer.tag != 0x30 or outer.end != source.len) return error.InvalidCertificate;
    var offset = outer.content_start;
    const tbs = try next_element(source, &offset, outer.end, 0x30);
    _ = try next_element(source, &offset, outer.end, 0x30);
    _ = try next_element(source, &offset, outer.end, 0x03);
    if (offset != outer.end) return error.InvalidCertificate;
    var inner = tbs.content_start;
    const serial = (try next_element(source, &inner, tbs.end, 0x02)).content(source);
    if (serial.len == 0 or serial.len > 20) return error.InvalidCertificate;
    for (0..4) |_| _ = try next_element(source, &inner, tbs.end, 0x30);
    const key_info = try next_element(source, &inner, tbs.end, 0x30);
    if (inner != tbs.end) return error.UnsupportedCertificateVersion;
    var key_offset = key_info.content_start;
    const key_algorithm = try next_element(source, &key_offset, key_info.end, 0x30);
    const bits = (try next_element(source, &key_offset, key_info.end, 0x03)).content(source);
    if (key_offset != key_info.end) return error.InvalidCertificate;
    var algorithm_offset = key_algorithm.content_start;
    const oid = try next_element(source, &algorithm_offset, key_algorithm.end, 0x06);
    const curve = try next_element(source, &algorithm_offset, key_algorithm.end, 0x06);
    if (algorithm_offset != key_algorithm.end or
        !std.mem.eql(u8, oid.content(source), ec_public_oid) or
        !std.mem.eql(u8, curve.content(source), p256_oid))
        return error.DtlsUnsupportedCertificate;
    if (bits.len != 66 or bits[0] != 0) return error.InvalidCertificate;
    const result: certificate.Parsed = .{
        .raw = source,
        .tbs = tbs.encoded(source),
        .public_key = .{ .ecdsa_p256 = bits[1..] },
    };
    try signature.validate_key(result.public_key);
    return result;
}

const Builder = struct {
    buffer: []u8,
    used: u16 = 0,

    fn bytes(self: Builder) []const u8 {
        return self.buffer[0..self.used];
    }

    fn raw(self: *Builder, value: []const u8) !void {
        if (value.len > self.buffer.len - self.used) return error.BufferTooSmall;
        @memcpy(self.buffer[self.used..][0..value.len], value);
        self.used += @intCast(value.len);
    }

    fn element(self: *Builder, tag: u8, value: []const u8) !void {
        if (value.len > certificate_bytes_max) return error.DtlsCertificateLimit;
        var header: [4]u8 = .{ tag, 0, 0, 0 };
        const header_length: usize = switch (value.len) {
            0...127 => 2,
            128...255 => 3,
            else => 4,
        };
        if (header_length == 2) {
            header[1] = @intCast(value.len);
        } else if (header_length == 3) {
            header[1] = 0x81;
            header[2] = @intCast(value.len);
        } else {
            header[1] = 0x82;
            std.mem.writeInt(u16, header[2..4], @intCast(value.len), .big);
        }
        if (header_length + value.len > self.buffer.len - self.used) return error.BufferTooSmall;
        try self.raw(header[0..header_length]);
        try self.raw(value);
    }
};

fn build_certificate(identity: *Identity, now_sec: u64) !u16 {
    var tbs_body: [512]u8 = undefined;
    var tbs: [512]u8 = undefined;
    const public_key = identity.key_pair.public_key.toUncompressedSec1();
    const body = try build_tbs(public_key, now_sec, &tbs_body);
    var tbs_writer: Builder = .{ .buffer = &tbs };
    try tbs_writer.element(0x30, body);
    const signed = try identity.key_pair.sign(tbs_writer.bytes(), null);
    var signature_bytes: [Scheme.Signature.der_encoded_length_max]u8 = undefined;
    const encoded = signed.toDer(&signature_bytes);
    var bits: [1 + Scheme.Signature.der_encoded_length_max]u8 = undefined;
    bits[0] = 0;
    @memcpy(bits[1..][0..encoded.len], encoded);
    var body_buffer: [768]u8 = undefined;
    var outer_body: Builder = .{ .buffer = &body_buffer };
    try outer_body.raw(tbs_writer.bytes());
    try outer_body.raw(algorithm);
    try outer_body.element(3, bits[0 .. encoded.len + 1]);
    var outer: Builder = .{ .buffer = &identity.certificate };
    try outer.element(0x30, outer_body.bytes());
    return outer.used;
}

fn build_tbs(public_key: [65]u8, now_sec: u64, output: []u8) ![]const u8 {
    var writer: Builder = .{ .buffer = output };
    try writer.raw("\xa0\x03\x02\x01\x02");
    var serial_hash: [32]u8 = undefined;
    Sha256.hash(&public_key, &serial_hash, .{});
    serial_hash[0] = (serial_hash[0] & 0x7f) | 1;
    try writer.element(2, serial_hash[0..16]);
    try writer.raw(algorithm);
    try writer.raw(name);
    var validity_buffer: [64]u8 = undefined;
    var validity: Builder = .{ .buffer = &validity_buffer };
    try append_time(&validity, now_sec - 86400);
    try append_time(&validity, now_sec + 2592000);
    try writer.element(0x30, validity.bytes());
    try writer.raw(name);
    var public_buffer: [128]u8 = undefined;
    var public: Builder = .{ .buffer = &public_buffer };
    try public.raw(public_algorithm);
    var bits: [66]u8 = undefined;
    bits[0] = 0;
    @memcpy(bits[1..66], &public_key);
    try public.element(3, &bits);
    try writer.element(0x30, public.bytes());
    return writer.bytes();
}

fn append_time(writer: *Builder, seconds: u64) !void {
    const epoch: std.time.epoch.EpochSeconds = .{ .secs = seconds };
    const year_day = epoch.getEpochDay().calculateYearDay();
    const month_day = year_day.calculateMonthDay();
    const day = epoch.getDaySeconds();
    var output: [15]u8 = undefined;
    const format = "{d:0>4}{d:0>2}{d:0>2}{d:0>2}{d:0>2}{d:0>2}Z";
    const text = try std.fmt.bufPrint(&output, format, .{
        year_day.year,
        month_day.month.numeric(),
        @as(u8, month_day.day_index) + 1,
        day.getHoursIntoDay(),
        day.getMinutesIntoHour(),
        day.getSecondsIntoMinute(),
    });
    try writer.element(
        if (year_day.year < 2050) 23 else 24,
        if (year_day.year < 2050) text[2..] else text,
    );
}

test "DTLS identity: generated P256 certificate signs itself and binds its SHA256 fingerprint" {
    var identity = try Identity.init(.{ .private_seed = @splat(0x42), .now_sec = 1793741712 });
    const source = try identity.certificate_bytes();
    const parsed = try authenticate_certificate(source, identity.fingerprint);
    try std.testing.expectEqual(@as(u64, 1793741712 - 86400), parsed.not_before_sec);
    try std.testing.expectEqual(@as(u64, 1793741712 + 2592000), parsed.not_after_sec);
    try signature.verify(.{
        .algorithm = .ecdsa_p256_sha256,
        .key = parsed.public_key,
        .message = parsed.tbs,
        .signature = parsed.signature,
    });
    var wrong = identity.fingerprint;
    wrong.hash[0] ^= 1;
    try std.testing.expectError(
        error.DtlsFingerprintMismatch,
        authenticate_certificate(source, wrong),
    );
    var hash: [32]u8 = undefined;
    Sha256.hash("transcript", &hash, .{});
    var output: [72]u8 = undefined;
    try signature.verify(.{
        .algorithm = .ecdsa_p256_sha256,
        .key = parsed.public_key,
        .message = "transcript",
        .signature = try identity.sign_hash(hash, &output),
    });
    identity.clear();
    try std.testing.expect(std.mem.allEqual(u8, std.mem.asBytes(&identity.key_pair), 0));
    try std.testing.expectError(error.DtlsClosed, identity.certificate_bytes());
    try std.testing.expectError(error.DtlsClosed, identity.sign_hash(hash, &output));
}

test "DTLS identity: fingerprint rejects malformed separators algorithms lengths and digits" {
    const fingerprint: Fingerprint = .{ .hash = @splat(0xab) };
    var output: [fingerprint_text_bytes]u8 = undefined;
    const text = try fingerprint.encode(&output);
    try std.testing.expectEqualDeep(fingerprint, try Fingerprint.parse(text));
    for (0..text.len) |length| {
        if (Fingerprint.parse(text[0..length])) |_| return error.TestExpectedError else |_| {}
    }
    for (&output) |*byte| byte.* = std.ascii.toLower(byte.*);
    try std.testing.expectEqualDeep(fingerprint, try Fingerprint.parse(&output));
    try std.testing.expectError(
        error.DtlsInvalidFingerprint,
        Fingerprint.parse(text[0 .. text.len - 1]),
    );
    output[8] = 'g';
    try std.testing.expectError(error.DtlsInvalidFingerprint, Fingerprint.parse(&output));
    output[8] = 'a';
    output[10] = '-';
    try std.testing.expectError(error.DtlsInvalidFingerprint, Fingerprint.parse(&output));
    try std.testing.expectError(error.DtlsUnsupportedFingerprint, Fingerprint.parse("sha-1 AB"));
}

test "DTLS identity: bounded time range covers UTC to GeneralizedTime without overflow" {
    for ([_]u64{ 86400, 2524608000, 253402300799 - 2592000 }) |now_sec| {
        var identity = try Identity.init(.{ .private_seed = @splat(0x42), .now_sec = now_sec });
        const parsed = try certificate.parse(try identity.certificate_bytes());
        try std.testing.expectEqual(now_sec - 86400, parsed.not_before_sec);
        try std.testing.expectEqual(now_sec + 2592000, parsed.not_after_sec);
    }
    try std.testing.expectError(error.DtlsInvalidIdentityTime, Identity.init(.{
        .private_seed = @splat(0x42),
        .now_sec = std.math.maxInt(u64),
    }));
}

const version_one_hex =
    "3082011b3081c2020300e819300a06082a8648ce3d04030230193117301506035504030c0e6c6962" ++
    "646174616368616e6e656c301e170d3236313131313038323032385a170d32373131313130393230" ++
    "32385a30193117301506035504030c0e6c6962646174616368616e6e656c3059301306072a8648ce" ++
    "3d020106082a8648ce3d03010703420004769847a5ae910538ba1407996e0ee6b93b2864df160ae4" ++
    "353d863c10b11a2a954d4253e532703c97e5ecb702c7fb52db2c7c78666af28abbf4ce3d12af5df8" ++
    "a2300a06082a8648ce3d040302034800304502205edb21d42df5e344f4c5de9294085545108c98cf" ++
    "085e9392e91b9149c3c4d15a022100bbc6d83f1b61dd509b6e3de2af594b08d0d3e84c291963db03" ++
    "7428083e8bfdc1";

test "DTLS identity: pinned libdatachannel version one certificate yields its P256 key" {
    var source: [version_one_hex.len / 2]u8 = undefined;
    _ = try std.fmt.hexToBytes(&source, version_one_hex);
    var trusted: Fingerprint = undefined;
    Sha256.hash(&source, &trusted.hash, .{});
    const parsed = try authenticate_certificate(&source, trusted);
    try std.testing.expectEqual(@as(usize, 65), parsed.public_key.ecdsa_p256.len);
    try std.testing.expectEqual(@as(u8, 4), parsed.public_key.ecdsa_p256[0]);
    try std.testing.expectEqual(@as(u8, 0x76), parsed.public_key.ecdsa_p256[1]);
    var wrong = trusted;
    wrong.hash[0] ^= 1;
    try std.testing.expectError(
        error.DtlsFingerprintMismatch,
        authenticate_certificate(&source, wrong),
    );
    var corrupt = source;
    corrupt[corrupt.len - 70] ^= 0xff;
    Sha256.hash(&corrupt, &trusted.hash, .{});
    if (authenticate_certificate(&corrupt, trusted)) |_| {
        return error.TestUnexpectedSuccess;
    } else |_| {}
    Sha256.hash(source[0 .. source.len - 1], &trusted.hash, .{});
    if (authenticate_certificate(source[0 .. source.len - 1], trusted)) |_| {
        return error.TestUnexpectedSuccess;
    } else |_| {}
}
