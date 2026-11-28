const std = @import("std");
const der = @import("der.zig");
const signature = @import("signature.zig");

pub const bytes_max = der.bytes_max;
pub const extensions_max = 32;
pub const names_max = 64;
pub const digital_signature: u16 = 1;
pub const key_cert_sign: u16 = 1 << 5;
const ed25519_oid = "\x2b\x65\x70";
const server_auth_oid = "\x2b\x06\x01\x05\x05\x07\x03\x01";

pub const SignatureAlgorithm = enum {
    ed25519,
    ecdsa_sha256,
    ecdsa_sha384,
    rsa_pkcs1_sha256,
    rsa_pkcs1_sha384,
    rsa_pkcs1_sha512,
};

pub const Parsed = struct {
    raw: []const u8,
    tbs: []const u8 = &.{},
    issuer: []const u8 = &.{},
    subject: []const u8 = &.{},
    public_key: signature.Key = .{ .ed25519 = &.{} },
    signature: []const u8 = &.{},
    signature_algorithm: SignatureAlgorithm = .ed25519,
    not_before_sec: u64 = 0,
    not_after_sec: u64 = 0,
    is_ca: bool = false,
    basic_constraints_present: bool = false,
    path_len: ?u32 = null,
    key_usage: ?u16 = null,
    eku_present: bool = false,
    server_auth: bool = false,
    san: []const u8 = &.{},
    san_critical: bool = false,
};

const Cursor = struct {
    source: []const u8,
    offset: u32,
    end: u32,

    fn inside(source: []const u8, element: der.Element) Cursor {
        return .{ .source = source, .offset = element.content_start, .end = element.end };
    }

    fn next(self: *Cursor) !der.Element {
        if (self.offset >= self.end) return error.InvalidCertificate;
        const element = try der.read(self.source, self.offset);
        if (element.end > self.end) return error.InvalidCertificate;
        self.offset = element.end;
        return element;
    }

    fn expect(self: *Cursor, tag: u8) !der.Element {
        const element = try self.next();
        if (element.tag != tag) return error.InvalidCertificate;
        return element;
    }

    fn finish(self: Cursor) !void {
        if (self.offset != self.end) return error.InvalidCertificate;
    }
};

pub const Anchor = struct {
    raw: []const u8,
    subject: []const u8,
    public_key: signature.Key,
    not_before_sec: u64,
    not_after_sec: u64,
    is_ca: bool,
    basic_constraints_present: bool,
    path_len: ?u32,
    key_usage: ?u16,
    eku_present: bool,
    server_auth: bool,
};

const Role = enum { peer_certificate, trust_anchor };

pub fn parse(source: []const u8) !Parsed {
    return parse_source(source, .peer_certificate);
}

pub fn parse_anchor(source: []const u8) !Anchor {
    const parsed = try parse_source(source, .trust_anchor);
    return .{
        .raw = parsed.raw,
        .subject = parsed.subject,
        .public_key = parsed.public_key,
        .not_before_sec = parsed.not_before_sec,
        .not_after_sec = parsed.not_after_sec,
        .is_ca = parsed.is_ca,
        .basic_constraints_present = parsed.basic_constraints_present,
        .path_len = parsed.path_len,
        .key_usage = parsed.key_usage,
        .eku_present = parsed.eku_present,
        .server_auth = parsed.server_auth,
    };
}

fn parse_source(source: []const u8, role: Role) !Parsed {
    try der.validate(source);
    const outer = try der.read(source, 0);
    if (outer.tag != 0x30) return error.InvalidCertificate;
    var cursor = Cursor.inside(source, outer);
    const tbs = try cursor.expect(0x30);
    const algorithm = try cursor.expect(0x30);
    try validate_algorithm_structure(source, algorithm);
    const algorithm_kind = if (role == .peer_certificate)
        try parse_algorithm(source, algorithm)
    else
        SignatureAlgorithm.ed25519;
    const bits = (try cursor.expect(3)).content(source);
    if (bits.len < 2 or bits.len > 513 or bits[0] != 0) return error.InvalidCertificate;
    try cursor.finish();
    var result = Parsed{ .raw = source, .tbs = tbs.encoded(source) };
    result.signature = bits[1..];
    result.signature_algorithm = algorithm_kind;
    if (role == .peer_certificate) try validate_signature_encoding(algorithm_kind, result.signature);
    try parse_tbs(source, tbs, &result, .{
        .outer_algorithm = algorithm.encoded(source),
        .role = role,
    });
    return result;
}

const TbsOptions = struct { outer_algorithm: []const u8, role: Role };

fn validate_algorithm_structure(source: []const u8, element: der.Element) !void {
    var cursor = Cursor.inside(source, element);
    _ = try cursor.expect(6);
    if (cursor.offset != cursor.end) _ = try cursor.next();
    try cursor.finish();
}

fn parse_tbs(
    source: []const u8,
    tbs: der.Element,
    result: *Parsed,
    options: TbsOptions,
) !void {
    var cursor = Cursor.inside(source, tbs);
    const version = try cursor.expect(0xa0);
    if (!std.mem.eql(u8, version.content(source), "\x02\x01\x02")) {
        return error.UnsupportedCertificateVersion;
    }
    const serial = (try cursor.expect(2)).content(source);
    if (serial.len == 0 or serial.len > 20 or serial[0] >= 128) return error.InvalidCertificate;
    const inner_algorithm = try cursor.expect(0x30);
    if (options.role == .peer_certificate) _ = try parse_algorithm(source, inner_algorithm);
    if (!std.mem.eql(u8, inner_algorithm.encoded(source), options.outer_algorithm))
        return error.CertificateAlgorithmMismatch;
    const issuer = try cursor.expect(0x30);
    if (issuer.content(source).len == 0) return error.InvalidCertificate;
    try validate_name(source, issuer);
    result.issuer = issuer.encoded(source);
    try parse_validity(source, try cursor.expect(0x30), result);
    const subject = try cursor.expect(0x30);
    try validate_name(source, subject);
    result.subject = subject.encoded(source);
    try parse_public_key(source, try cursor.expect(0x30), result);
    if (cursor.offset != cursor.end) {
        const extensions = try cursor.next();
        if (extensions.tag != 0xa3) return error.UnsupportedCertificateConstraint;
        try parse_extensions(source, extensions, result, options.role);
    }
    try cursor.finish();
    if (subject.content(source).len == 0) {
        const issues_crls = (result.key_usage orelse 0) & (1 << 6) != 0;
        if (result.is_ca or issues_crls or result.san.len == 0 or !result.san_critical)
            return error.InvalidCertificate;
    }
}

pub fn verification_algorithm(
    algorithm: SignatureAlgorithm,
    key: signature.Key,
) !signature.Algorithm {
    return switch (algorithm) {
        .ed25519 => if (key == .ed25519) .ed25519 else error.AlgorithmKeyMismatch,
        .ecdsa_sha256 => switch (key) {
            .ecdsa_p256 => .ecdsa_p256_sha256,
            .ecdsa_p384 => .ecdsa_p384_sha256,
            else => error.AlgorithmKeyMismatch,
        },
        .ecdsa_sha384 => switch (key) {
            .ecdsa_p256 => .ecdsa_p256_sha384,
            .ecdsa_p384 => .ecdsa_p384_sha384,
            else => error.AlgorithmKeyMismatch,
        },
        .rsa_pkcs1_sha256 => if (key == .rsa) .rsa_pkcs1_sha256 else error.AlgorithmKeyMismatch,
        .rsa_pkcs1_sha384 => if (key == .rsa) .rsa_pkcs1_sha384 else error.AlgorithmKeyMismatch,
        .rsa_pkcs1_sha512 => if (key == .rsa) .rsa_pkcs1_sha512 else error.AlgorithmKeyMismatch,
    };
}

fn parse_algorithm(source: []const u8, sequence: der.Element) !SignatureAlgorithm {
    var cursor = Cursor.inside(source, sequence);
    const oid = (try cursor.expect(6)).content(source);
    const algorithm: SignatureAlgorithm = if (std.mem.eql(u8, oid, ed25519_oid))
        .ed25519
    else if (std.mem.eql(u8, oid, "\x2a\x86\x48\xce\x3d\x04\x03\x02"))
        .ecdsa_sha256
    else if (std.mem.eql(u8, oid, "\x2a\x86\x48\xce\x3d\x04\x03\x03"))
        .ecdsa_sha384
    else if (std.mem.eql(u8, oid, "\x2a\x86\x48\x86\xf7\x0d\x01\x01\x0b"))
        .rsa_pkcs1_sha256
    else if (std.mem.eql(u8, oid, "\x2a\x86\x48\x86\xf7\x0d\x01\x01\x0c"))
        .rsa_pkcs1_sha384
    else if (std.mem.eql(u8, oid, "\x2a\x86\x48\x86\xf7\x0d\x01\x01\x0d"))
        .rsa_pkcs1_sha512
    else
        return error.UnsupportedCertificateAlgorithm;
    switch (algorithm) {
        .rsa_pkcs1_sha256, .rsa_pkcs1_sha384, .rsa_pkcs1_sha512 => {
            if ((try cursor.expect(5)).content(source).len != 0)
                return error.InvalidCertificate;
        },
        else => {},
    }
    try cursor.finish();
    return algorithm;
}

fn parse_public_key(source: []const u8, sequence: der.Element, result: *Parsed) !void {
    var cursor = Cursor.inside(source, sequence);
    var algorithm = Cursor.inside(source, try cursor.expect(0x30));
    const oid = (try algorithm.expect(6)).content(source);
    const bits = (try cursor.expect(3)).content(source);
    if (bits.len < 2 or bits[0] != 0) return error.InvalidCertificate;
    if (std.mem.eql(u8, oid, ed25519_oid)) {
        result.public_key = .{ .ed25519 = bits[1..] };
    } else if (std.mem.eql(u8, oid, "\x2a\x86\x48\xce\x3d\x02\x01")) {
        const curve = (try algorithm.expect(6)).content(source);
        if (std.mem.eql(u8, curve, "\x2a\x86\x48\xce\x3d\x03\x01\x07")) {
            result.public_key = .{ .ecdsa_p256 = bits[1..] };
        } else if (std.mem.eql(u8, curve, "\x2b\x81\x04\x00\x22")) {
            result.public_key = .{ .ecdsa_p384 = bits[1..] };
        } else return error.UnsupportedCertificateAlgorithm;
    } else if (std.mem.eql(u8, oid, "\x2a\x86\x48\x86\xf7\x0d\x01\x01\x01")) {
        _ = try algorithm.expect(5);
        result.public_key = .{ .rsa = try parse_rsa_key(bits[1..]) };
    } else return error.UnsupportedCertificateAlgorithm;
    try algorithm.finish();
    try cursor.finish();
    try signature.validate_key(result.public_key);
}

fn parse_rsa_key(source: []const u8) !signature.RsaKey {
    try der.validate(source);
    const root = try der.read(source, 0);
    if (root.tag != 0x30) return error.InvalidCertificate;
    var cursor = Cursor.inside(source, root);
    const modulus = try unsigned_integer((try cursor.expect(2)).content(source));
    const exponent = try unsigned_integer((try cursor.expect(2)).content(source));
    try cursor.finish();
    return .{ .modulus = modulus, .exponent = exponent };
}

fn unsigned_integer(source: []const u8) ![]const u8 {
    if (source.len == 0 or source[0] & 0x80 != 0) return error.InvalidCertificate;
    const bytes = if (source[0] == 0) source[1..] else source;
    if (bytes.len == 0) return error.InvalidCertificate;
    return bytes;
}

fn validate_signature_encoding(algorithm: SignatureAlgorithm, bytes: []const u8) !void {
    switch (algorithm) {
        .ed25519 => if (bytes.len != 64) return error.InvalidCertificate,
        .rsa_pkcs1_sha256, .rsa_pkcs1_sha384, .rsa_pkcs1_sha512 => switch (bytes.len) {
            256, 384, 512 => {},
            else => return error.InvalidCertificate,
        },
        .ecdsa_sha256, .ecdsa_sha384 => {
            if (bytes.len > 104) return error.InvalidCertificate;
            try der.validate(bytes);
            const root = try der.read(bytes, 0);
            if (root.tag != 0x30) return error.InvalidCertificate;
            var cursor = Cursor.inside(bytes, root);
            for (0..2) |_| {
                const scalar = try unsigned_integer((try cursor.expect(2)).content(bytes));
                if (scalar.len > 48 or std.mem.allEqual(u8, scalar, 0))
                    return error.InvalidCertificate;
            }
            try cursor.finish();
        },
    }
}

fn validate_name(source: []const u8, sequence: der.Element) !void {
    var names = Cursor.inside(source, sequence);
    while (names.offset != names.end) {
        var attributes = Cursor.inside(source, try names.expect(0x31));
        if (attributes.offset == attributes.end) return error.InvalidCertificate;
        while (attributes.offset != attributes.end) {
            var attribute = Cursor.inside(source, try attributes.expect(0x30));
            _ = try attribute.expect(6);
            const text = try attribute.next();
            try validate_name_text(text.tag, text.content(source));
            try attribute.finish();
        }
    }
}

fn validate_name_text(tag: u8, value: []const u8) !void {
    if (value.len == 0 or value.len > 1024) return error.InvalidCertificate;
    switch (tag) {
        12 => if (std.mem.indexOfScalar(u8, value, 0) != null) return error.InvalidCertificate,
        19 => for (value) |byte| {
            if (!std.ascii.isAlphanumeric(byte) and
                std.mem.indexOfScalar(u8, " '()+,-./:=?", byte) == null)
            {
                return error.InvalidCertificate;
            }
        },
        20 => for (value) |byte| {
            if (byte < 32 or byte > 126) return error.InvalidCertificate;
        },
        22 => for (value) |byte| {
            if (byte == 0 or byte >= 128) return error.InvalidCertificate;
        },
        30 => {
            if (value.len % 2 != 0) return error.InvalidCertificate;
            var offset: usize = 0;
            while (offset < value.len) : (offset += 2) {
                const unit = std.mem.readInt(u16, value[offset..][0..2], .big);
                if (unit == 0 or (unit >= 0xd800 and unit <= 0xdfff)) {
                    return error.InvalidCertificate;
                }
            }
        },
        else => return error.UnsupportedCertificateName,
    }
}

fn parse_validity(source: []const u8, sequence: der.Element, result: *Parsed) !void {
    var cursor = Cursor.inside(source, sequence);
    const first = try cursor.next();
    const last = try cursor.next();
    result.not_before_sec = try parse_time(first.tag, first.content(source));
    result.not_after_sec = try parse_time(last.tag, last.content(source));
    if (result.not_before_sec > result.not_after_sec) return error.InvalidCertificateTime;
    try cursor.finish();
}

fn parse_time(tag: u8, source: []const u8) !u64 {
    const year_bytes: usize = switch (tag) {
        23 => 2,
        24 => 4,
        else => return error.InvalidCertificateTime,
    };
    if (source.len != year_bytes + 11 or source[source.len - 1] != 'Z') {
        return error.InvalidCertificateTime;
    }
    var year = try digits(source[0..year_bytes]);
    if (year_bytes == 2) year += if (year >= 50) @as(u16, 1900) else 2000;
    if (year < 1970 or year > 9999) return error.InvalidCertificateTime;
    const month = try digits(source[year_bytes..][0..2]);
    const day = try digits(source[year_bytes + 2 ..][0..2]);
    const hour = try digits(source[year_bytes + 4 ..][0..2]);
    const minute = try digits(source[year_bytes + 6 ..][0..2]);
    const second = try digits(source[year_bytes + 8 ..][0..2]);
    if (month == 0 or month > 12 or day == 0 or
        hour > 23 or minute > 59 or second > 59) return error.InvalidCertificateTime;
    if (day > std.time.epoch.getDaysInMonth(year, @fromBackingInt(@intCast(month)))) {
        return error.InvalidCertificateTime;
    }
    const previous: u64 = year - 1;
    var days = previous * 365 + previous / 4 - previous / 100 + previous / 400 - 719162;
    for (1..month) |index| {
        days += std.time.epoch.getDaysInMonth(year, @fromBackingInt(@intCast(index)));
    }
    return (days + day - 1) * 86400 + @as(u64, hour) * 3600 + minute * 60 + second;
}

fn digits(source: []const u8) !u16 {
    var value: u16 = 0;
    for (source) |byte| {
        if (!std.ascii.isDigit(byte)) return error.InvalidCertificateTime;
        value = value * 10 + byte - '0';
    }
    return value;
}

fn parse_extensions(source: []const u8, wrapper: der.Element, result: *Parsed, role: Role) !void {
    var outer = Cursor.inside(source, wrapper);
    var extensions = Cursor.inside(source, try outer.expect(0x30));
    try outer.finish();
    if (extensions.offset == extensions.end) return error.InvalidCertificate;
    var seen: [extensions_max][]const u8 = undefined;
    var count: usize = 0;
    while (extensions.offset != extensions.end) {
        if (count == extensions_max) return error.TooManyCertificateExtensions;
        var extension = Cursor.inside(source, try extensions.expect(0x30));
        const oid = (try extension.expect(6)).content(source);
        for (seen[0..count]) |previous| {
            if (std.mem.eql(u8, previous, oid)) return error.DuplicateCertificateExtension;
        }
        seen[count] = oid;
        count += 1;
        var value = try extension.next();
        const critical = value.tag == 1;
        if (critical) {
            if (value.content(source)[0] != 255) return error.InvalidCertificate;
            value = try extension.next();
        }
        if (value.tag != 4) return error.InvalidCertificate;
        try extension.finish();
        try parse_extension(oid, value.content(source), critical, result, role);
    }
}

fn parse_extension(
    oid: []const u8,
    value: []const u8,
    critical: bool,
    result: *Parsed,
    role: Role,
) !void {
    if (role == .trust_anchor and !critical and !known_extension(oid) and
        !unsupported_constraint(oid)) return;
    try der.validate(value);
    if (std.mem.eql(u8, oid, "\x55\x1d\x13")) {
        try parse_basic_constraints(value, result);
    } else if (std.mem.eql(u8, oid, "\x55\x1d\x0f")) {
        result.key_usage = try parse_key_usage(value, role);
    } else if (std.mem.eql(u8, oid, "\x55\x1d\x25")) {
        try parse_extended_usage(value, result);
    } else if (std.mem.eql(u8, oid, "\x55\x1d\x11")) {
        try validate_san(value);
        result.san = value;
        result.san_critical = critical;
    } else if (std.mem.eql(u8, oid, "\x55\x1d\x20")) {
        if (critical) return error.UnsupportedCertificateConstraint;
        try validate_policies(value);
    } else if (unsupported_constraint(oid)) {
        return error.UnsupportedCertificateConstraint;
    } else if (critical) return error.UnsupportedCriticalCertificateExtension;
}

fn known_extension(oid: []const u8) bool {
    if (oid.len != 3 or oid[0] != 0x55 or oid[1] != 0x1d) return false;
    return switch (oid[2]) {
        0x13, 0x0f, 0x25, 0x11, 0x20 => true,
        else => false,
    };
}

fn unsupported_constraint(oid: []const u8) bool {
    if (oid.len != 3 or oid[0] != 0x55 or oid[1] != 0x1d) return false;
    return switch (oid[2]) {
        0x1e, 0x21, 0x24, 0x36 => true,
        else => false,
    };
}

fn validate_policies(source: []const u8) !void {
    const root = try der.read(source, 0);
    if (root.tag != 0x30) return error.InvalidCertificate;
    var cursor = Cursor.inside(source, root);
    if (cursor.offset == cursor.end) return error.InvalidCertificate;
    var seen: [extensions_max][]const u8 = undefined;
    var count: usize = 0;
    while (cursor.offset != cursor.end) {
        if (count == seen.len) return error.TooManyCertificateExtensions;
        var policy = Cursor.inside(source, try cursor.expect(0x30));
        const oid = (try policy.expect(6)).content(source);
        for (seen[0..count]) |previous| {
            if (std.mem.eql(u8, oid, previous)) return error.InvalidCertificate;
        }
        seen[count] = oid;
        count += 1;
        if (policy.offset != policy.end)
            try validate_policy_qualifiers(source, try policy.expect(0x30));
        try policy.finish();
    }
}

fn validate_policy_qualifiers(source: []const u8, sequence: der.Element) !void {
    var cursor = Cursor.inside(source, sequence);
    if (cursor.offset == cursor.end) return error.InvalidCertificate;
    var count: usize = 0;
    while (cursor.offset != cursor.end) {
        if (count == extensions_max) return error.TooManyCertificateExtensions;
        count += 1;
        var qualifier = Cursor.inside(source, try cursor.expect(0x30));
        _ = try qualifier.expect(6);
        _ = try qualifier.next();
        try qualifier.finish();
    }
}

fn parse_basic_constraints(source: []const u8, result: *Parsed) !void {
    const root = try der.read(source, 0);
    if (root.tag != 0x30) return error.InvalidCertificate;
    var cursor = Cursor.inside(source, root);
    result.basic_constraints_present = true;
    if (cursor.offset == cursor.end) return;
    var value = try cursor.next();
    if (value.tag == 1) {
        if (value.content(source)[0] != 255) return error.InvalidCertificate;
        result.is_ca = true;
        if (cursor.offset == cursor.end) return;
        value = try cursor.next();
    }
    if (value.tag != 2 or !result.is_ca) return error.InvalidCertificate;
    const encoded = value.content(source);
    if (encoded.len == 0 or encoded.len > 5 or encoded[0] >= 128) return error.InvalidCertificate;
    var number: u64 = 0;
    for (encoded) |byte| number = number * 256 + byte;
    if (number > std.math.maxInt(u32)) return error.InvalidCertificate;
    result.path_len = @intCast(number);
    try cursor.finish();
}

fn parse_key_usage(source: []const u8, role: Role) !u16 {
    const root = try der.read(source, 0);
    if (root.tag != 3) return error.InvalidCertificate;
    const bits = root.content(source);
    if (bits.len < 2 or bits.len > 3) return error.InvalidCertificate;
    const count = (bits.len - 1) * 8 - bits[0];
    if (role == .peer_certificate and (bits[bits.len - 1] == 0 or
        count > 9 or @ctz(bits[bits.len - 1]) != bits[0])) return error.InvalidCertificate;
    var usage: u16 = 0;
    for (0..count) |index| {
        if (bits[1 + index / 8] & (@as(u8, 0x80) >> @as(u3, @intCast(index % 8))) != 0) {
            if (index >= 9) return error.InvalidCertificate;
            usage |= @as(u16, 1) << @as(u4, @intCast(index));
        }
    }
    if (usage == 0) return error.InvalidCertificate;
    return usage;
}

fn parse_extended_usage(source: []const u8, result: *Parsed) !void {
    const root = try der.read(source, 0);
    if (root.tag != 0x30) return error.InvalidCertificate;
    var cursor = Cursor.inside(source, root);
    if (cursor.offset == cursor.end) return error.InvalidCertificate;
    var seen: [extensions_max][]const u8 = undefined;
    var count: usize = 0;
    while (cursor.offset != cursor.end) {
        if (count == seen.len) return error.TooManyCertificateExtensions;
        const oid = (try cursor.expect(6)).content(source);
        for (seen[0..count]) |previous| {
            if (std.mem.eql(u8, oid, previous)) return error.InvalidCertificate;
        }
        seen[count] = oid;
        count += 1;
        if (std.mem.eql(u8, oid, server_auth_oid)) result.server_auth = true;
    }
    result.eku_present = true;
}

fn validate_san(source: []const u8) !void {
    const root = try der.read(source, 0);
    if (root.tag != 0x30) return error.InvalidCertificate;
    var cursor = Cursor.inside(source, root);
    if (cursor.offset == cursor.end) return error.InvalidCertificate;
    var count: usize = 0;
    while (cursor.offset != cursor.end) {
        if (count == names_max) return error.TooManyCertificateNames;
        count += 1;
        const name = try cursor.next();
        switch (name.tag) {
            0xa0, 0x81, 0x82, 0xa3, 0xa4, 0xa5, 0x86, 0x87, 0x88 => {},
            else => return error.InvalidCertificate,
        }
        const value = name.content(source);
        switch (name.tag) {
            0x81, 0x82, 0x86 => {
                if (value.len == 0 or (name.tag == 0x82 and value.len > 253)) {
                    return error.InvalidCertificate;
                }
                for (value) |byte| {
                    if (byte <= 32 or byte >= 127) return error.InvalidCertificate;
                }
            },
            0x87 => if (value.len != 4 and value.len != 16) return error.InvalidCertificate,
            0x88 => try der.validate_oid(value),
            else => {},
        }
    }
}

const fixtures = @import("testing/certificates.zig");

fn test_options() fixtures.Options {
    return .{
        .subject = "tracker.test",
        .issuer = "root",
        .subject_seed = @splat(1),
        .issuer_seed = @splat(2),
        .key_usage = digital_signature,
        .server_auth = true,
        .dns_name = "tracker.test",
    };
}

test "certificate parser: Ed25519 fields borrow exact canonical signed bytes" {
    var buffer: [fixtures.bytes_max]u8 = undefined;
    const source = try fixtures.create(test_options(), &buffer);
    const parsed = try parse(source);
    try std.testing.expectEqual(@intFromPtr(source.ptr), @intFromPtr(parsed.raw.ptr));
    try std.testing.expect(@intFromPtr(parsed.tbs.ptr) >= @intFromPtr(source.ptr));
    try std.testing.expect(parsed.tbs.len < source.len);
    try std.testing.expectEqual(SignatureAlgorithm.ed25519, parsed.signature_algorithm);
    try expect_borrowed(source, parsed.signature);
    try expect_borrowed(source, parsed.public_key.ed25519);
    try std.testing.expect(parsed.basic_constraints_present and !parsed.is_ca);
    try std.testing.expectEqual(@as(?u16, 1), parsed.key_usage);
    try std.testing.expect(parsed.eku_present and parsed.server_auth and parsed.san.len != 0);
    const issuer = try std.crypto.sign.Ed25519.KeyPair.generateDeterministic(@splat(2));
    try std.crypto.sign.Ed25519.Signature.fromBytes(parsed.signature[0..64].*).verify(
        parsed.tbs,
        issuer.public_key,
    );
    const subject = try std.crypto.sign.Ed25519.KeyPair.generateDeterministic(@splat(1));
    try std.testing.expectEqualSlices(u8, &subject.public_key.toBytes(), parsed.public_key.ed25519);
    try std.testing.expectEqual(try parse_time(23, "261001000000Z"), parsed.not_before_sec);
}

test "certificate parser: empty subject requires critical SAN and cannot issue certificates or CRLs" {
    var buffer: [fixtures.bytes_max]u8 = undefined;
    var options = test_options();
    options.subject = "";
    options.san_critical = true;
    const source = try fixtures.create(options, &buffer);
    const parsed = try parse(source);
    try std.testing.expectEqualSlices(u8, "\x30\x00", parsed.subject);
    const issuer = try std.crypto.sign.Ed25519.KeyPair.generateDeterministic(options.issuer_seed);
    try verify_profile_certificate(parsed, .{
        .raw = &.{},
        .public_key = .{ .ed25519 = &issuer.public_key.toBytes() },
    });
    options.san_critical = false;
    try std.testing.expectError(error.InvalidCertificate, parse(try fixtures.create(options, &buffer)));
    options.san_critical = true;
    options.dns_name = null;
    try std.testing.expectError(error.InvalidCertificate, parse(try fixtures.create(options, &buffer)));
    options.dns_name = "tracker.test";
    options.is_ca = true;
    try std.testing.expectError(error.InvalidCertificate, parse(try fixtures.create(options, &buffer)));
    options.is_ca = false;
    options.key_usage = 1 << 6;
    try std.testing.expectError(error.InvalidCertificate, parse(try fixtures.create(options, &buffer)));
    options.key_usage = digital_signature;
    options.subject = "tracker.test";
    options.issuer = "";
    try std.testing.expectError(error.InvalidCertificate, parse(try fixtures.create(options, &buffer)));
}

test "certificate parser: zero serial preserves signature checks and negative serial rejects" {
    var buffer: [fixtures.bytes_max]u8 = undefined;
    const source = try fixtures.create(test_options(), &buffer);
    const prefix = "\xa0\x03\x02\x01\x02\x02\x01\x01";
    const index = std.mem.indexOf(u8, source, prefix) orelse return error.TestUnexpectedResult;
    buffer[index + prefix.len - 1] = 0;
    const parsed = try parse(source);
    const issuer = try std.crypto.sign.Ed25519.KeyPair.generateDeterministic(@splat(2));
    try std.testing.expectError(error.SignatureMismatch, signature.verify(.{
        .algorithm = .ed25519,
        .key = .{ .ed25519 = &issuer.public_key.toBytes() },
        .message = parsed.tbs,
        .signature = parsed.signature,
    }));
    buffer[index + prefix.len - 1] = 0x80;
    try std.testing.expectError(error.InvalidCertificate, parse(source));
}

test "certificate parser: public zero serial authorities retain valid self signatures" {
    inline for (.{
        "godaddy-g2",    "starfield-g2",    "starfield-services-g2",
        "secom-rootca2", "harica-rsa-2015", "harica-ecc-2015",
    }) |name| {
        const parsed = try parse(@embedFile("testing/public_roots/" ++ name ++ ".der"));
        try std.testing.expect(parsed.is_ca);
        try std.testing.expectEqualSlices(u8, parsed.issuer, parsed.subject);
        try verify_profile_certificate(parsed, parsed);
    }
}

test "certificate parser: CA path length KU and optional EKU remain distinct" {
    var options = test_options();
    var buffer: [fixtures.bytes_max]u8 = undefined;
    options.is_ca = true;
    options.path_len = std.math.maxInt(u32);
    options.key_usage = key_cert_sign | (1 << 6);
    options.server_auth = false;
    const parsed = try parse(try fixtures.create(options, &buffer));
    try std.testing.expect(parsed.is_ca and parsed.basic_constraints_present);
    try std.testing.expectEqual(@as(?u32, std.math.maxInt(u32)), parsed.path_len);
    try std.testing.expectEqual(@as(?u16, 96), parsed.key_usage);
    try std.testing.expect(parsed.eku_present and !parsed.server_auth);
    options.include_basic_constraints = false;
    options.key_usage = null;
    options.server_auth = null;
    const absent = try parse(try fixtures.create(options, &buffer));
    try std.testing.expect(!absent.basic_constraints_present and absent.key_usage == null);
    try std.testing.expect(!absent.eku_present);
}

test "certificate parser: calendar dates times and reversed validity reject" {
    try std.testing.expectEqual(@as(u64, 0), try parse_time(23, "700101000000Z"));
    try std.testing.expectEqual(@as(u64, 951782400), try parse_time(24, "20000229000000Z"));
    for ([_][]const u8{
        "690101000000Z", "261301000000Z",     "261032000000Z", "260229000000Z",
        "261001240000Z", "261001006000Z",     "261001000060Z", "261001000000X",
        "26100100000Z",  "261001000000+0000", "2610010000x0Z",
    }) |source| try std.testing.expectError(error.InvalidCertificateTime, parse_time(23, source));
    try std.testing.expectError(error.InvalidCertificateTime, parse_time(24, "21000229000000Z"));
    var options = test_options();
    options.not_before = "301001000000Z";
    options.not_after = "261001000000Z";
    var buffer: [fixtures.bytes_max]u8 = undefined;
    try std.testing.expectError(
        error.InvalidCertificateTime,
        parse(try fixtures.create(options, &buffer)),
    );
}

test "certificate parser: duplicate critical and unsupported constraints fail closed" {
    var options = test_options();
    var buffer: [fixtures.bytes_max]u8 = undefined;
    options.extra_extension = .{ .oid = "\x55\x1d\x13", .value = "\x30\x00" };
    try std.testing.expectError(
        error.DuplicateCertificateExtension,
        parse(try fixtures.create(options, &buffer)),
    );
    options.extra_extension = .{ .oid = "\x2a\x03\x04", .critical = true, .value = "\x05\x00" };
    try std.testing.expectError(
        error.UnsupportedCriticalCertificateExtension,
        parse(try fixtures.create(options, &buffer)),
    );
    options.extra_extension.?.critical = false;
    _ = try parse(try fixtures.create(options, &buffer));
    for ([_]u8{ 0x1e, 0x21, 0x24, 0x36 }) |last| {
        const oid = [_]u8{ 0x55, 0x1d, last };
        options.extra_extension = .{ .oid = &oid, .value = "\x30\x00" };
        try std.testing.expectError(
            error.UnsupportedCertificateConstraint,
            parse(try fixtures.create(options, &buffer)),
        );
    }
}

test "certificate parser: noncritical policies validate structure but critical policies reject" {
    const policy = "\x30\x04\x06\x02\x2a\x03";
    var options = test_options();
    var buffer: [fixtures.bytes_max]u8 = undefined;
    options.extra_extension = .{ .oid = "\x55\x1d\x20", .value = "\x30\x06" ++ policy };
    _ = try parse(try fixtures.create(options, &buffer));
    options.extra_extension.?.critical = true;
    try std.testing.expectError(
        error.UnsupportedCertificateConstraint,
        parse(try fixtures.create(options, &buffer)),
    );
    options.extra_extension.?.critical = false;
    for ([_][]const u8{
        "\x05\x00",         "\x30\x00",                                 "\x30\x0c" ++ policy ++ policy,
        "\x30\x02\x30\x00", "\x30\x08\x30\x06\x06\x02\x2a\x03\x30\x00",
    }) |invalid| {
        options.extra_extension.?.value = invalid;
        try std.testing.expectError(
            error.InvalidCertificate,
            parse(try fixtures.create(options, &buffer)),
        );
    }
    options.extra_extension.?.value =
        "\x30\x0f\x30\x0d\x06\x02\x2a\x03\x30\x07\x30\x05\x06\x01\x2a\x05\x00";
    _ = try parse(try fixtures.create(options, &buffer));
}

test "certificate parser: policy count is bounded independently of input bytes" {
    var source: [3 + (extensions_max + 1) * 6]u8 = undefined;
    source[0..3].* = .{ 0x30, 0x81, extensions_max * 6 };
    for (0..extensions_max + 1) |index| {
        const offset = 3 + index * 6;
        source[offset..][0..6].* = .{ 0x30, 4, 6, 2, 0x2a, @intCast(index + 1) };
    }
    try validate_policies(source[0 .. 3 + extensions_max * 6]);
    source[2] = (extensions_max + 1) * 6;
    try std.testing.expectError(error.TooManyCertificateExtensions, validate_policies(&source));
}

test "certificate parser: truncated tampered schemas and unsupported algorithms reject" {
    var buffer: [fixtures.bytes_max]u8 = undefined;
    const source = try fixtures.create(test_options(), &buffer);
    for (0..source.len) |length| {
        if (parse(source[0..length])) |_| return error.TestUnexpectedResult else |_| {}
    }
    const position = std.mem.indexOf(u8, source, "\x06\x03\x2b\x65\x70") orelse
        return error.TestUnexpectedResult;
    buffer[position + 4] = 0x6f;
    try std.testing.expectError(error.UnsupportedCertificateAlgorithm, parse(source));
    _ = try fixtures.create(test_options(), &buffer);
    const version = std.mem.indexOf(u8, source, "\xa0\x03\x02\x01\x02") orelse
        return error.TestUnexpectedResult;
    buffer[version + 4] = 1;
    try std.testing.expectError(error.UnsupportedCertificateVersion, parse(source));
    var large: [bytes_max + 1]u8 = undefined;
    try std.testing.expectError(error.DerTooLarge, parse(&large));
}

test "certificate parser: extension node and SAN quotas reject excessive records" {
    const count = extensions_max + 1;
    var source: [8 + count * 11]u8 = undefined;
    source[0..8].* = .{ 0xa3, 0x82, 1, 0x6f, 0x30, 0x82, 1, 0x6b };
    for (0..count) |index| {
        const entry = source[8 + index * 11 ..][0..11];
        entry.* = .{ 0x30, 9, 6, 3, 0x2a, 3, @intCast(index), 4, 2, 5, 0 };
    }
    try der.validate(&source);
    var parsed = Parsed{ .raw = &source };
    try std.testing.expectError(
        error.TooManyCertificateExtensions,
        parse_extensions(&source, try der.read(&source, 0), &parsed, .peer_certificate),
    );
    var names: [4 + (names_max + 1) * 3]u8 = undefined;
    names[0..3].* = .{ 0x30, 0x81, @intCast((names_max + 1) * 3) };
    for (0..names_max + 1) |index| names[3 + index * 3 ..][0..3].* = .{ 0x82, 1, 'x' };
    try std.testing.expectError(
        error.TooManyCertificateNames,
        validate_san(names[0 .. names.len - 1]),
    );
}

test "certificate parser: BC KU SAN and EKU malformed inner schemas fail explicitly" {
    for ([_][]const u8{
        "\x30\x03\x01\x01\x00",
        "\x30\x03\x02\x01\x00",
        "\x30\x06\x01\x01\xff\x02\x01\xff",
        "\x30\x06\x01\x01\xff\x05\x00\x05\x00",
    }) |source| {
        var parsed = Parsed{ .raw = source };
        if (parse_extension("\x55\x1d\x13", source, true, &parsed, .peer_certificate)) |_| {
            return error.TestUnexpectedResult;
        } else |_| {}
    }
    for ([_][]const u8{
        "\x03\x01\x00",         "\x03\x02\x00\x80", "\x03\x02\x07\x00",
        "\x03\x03\x00\x80\x01", "\x03\x02\x08\x80",
    }) |source| {
        var parsed = Parsed{ .raw = source };
        if (parse_extension("\x55\x1d\x0f", source, true, &parsed, .peer_certificate)) |_| {
            return error.TestUnexpectedResult;
        } else |_| {}
    }
    for ([_][]const u8{
        "\x30\x00",          "\x30\x03\xa2\x01x",    "\x30\x03\x82\x01\x00",
        "\x30\x03\x87\x01x", "\x30\x03\x81\x01\xff", "\x30\x03\x88\x01\x80",
    }) |source| {
        if (validate_san(source)) |_| return error.TestUnexpectedResult else |_| {}
    }
    var parsed = Parsed{ .raw = &.{} };
    try std.testing.expectError(error.InvalidCertificate, parse_extension(
        "\x55\x1d\x25",
        "\x30\x06\x06\x01\x2a\x06\x01\x2a",
        false,
        &parsed,
        .peer_certificate,
    ));
}

test "certificate anchors: legacy root signatures never enable unsupported peer signatures" {
    const source = @embedFile("testing/public_roots/anchor-sha1.der");
    try std.testing.expectError(error.UnsupportedCertificateAlgorithm, parse(source));
    const anchor = try parse_anchor(source);
    try std.testing.expect(anchor.is_ca and anchor.basic_constraints_present);
    try std.testing.expectEqual(@intFromPtr(source.ptr), @intFromPtr(anchor.raw.ptr));
    try expect_borrowed(source, anchor.subject);
    try signature.validate_key(anchor.public_key);
}

test "certificate anchors: unsupported public key curves remain rejected" {
    const source = @embedFile("testing/public_roots/anchor-ecdsa-sha512.der");
    try std.testing.expectError(error.UnsupportedCertificateAlgorithm, parse(source));
    try std.testing.expectError(error.UnsupportedCertificateAlgorithm, parse_anchor(source));
}

test "certificate names: ASCII Teletex attributes preserve strict bounded validation" {
    try validate_name_text(20, "Entrust.net legacy authority");
    try std.testing.expectError(error.InvalidCertificate, validate_name_text(20, ""));
    try std.testing.expectError(error.InvalidCertificate, validate_name_text(20, "a\x00b"));
    try std.testing.expectError(error.InvalidCertificate, validate_name_text(20, "\xff"));
    try std.testing.expectError(error.InvalidCertificate, validate_name_text(20, "\x1b"));
    try std.testing.expectError(error.InvalidCertificate, validate_name_text(20, "\x7f"));
}

test "certificate anchors: opaque noncritical metadata cannot bypass critical constraints" {
    var options = test_options();
    options.is_ca = true;
    options.extra_extension = .{ .oid = "\x2a\x03\x04", .value = "\x1b\x01x" };
    var buffer: [fixtures.bytes_max]u8 = undefined;
    const source = try fixtures.create(options, &buffer);
    try std.testing.expectError(error.UnsupportedDerTag, parse(source));
    _ = try parse_anchor(source);
    options.extra_extension.?.critical = true;
    if (parse_anchor(try fixtures.create(options, &buffer))) |_| {
        return error.TestUnexpectedResult;
    } else |_| {}
    options.extra_extension = .{ .oid = "\x55\x1d\x1e", .value = "\x30\x00" };
    try std.testing.expectError(
        error.UnsupportedCertificateConstraint,
        parse_anchor(try fixtures.create(options, &buffer)),
    );
}

test "certificate anchors: legacy trailing zero usage stays rejected on peer certificates" {
    inline for (.{ "anchor-trustwave-p256", "anchor-trustwave-p384" }) |name| {
        const source = @embedFile("testing/public_roots/" ++ name ++ ".der");
        try std.testing.expectError(error.InvalidCertificate, parse(source));
        const anchor = try parse_anchor(source);
        try std.testing.expect(anchor.is_ca);
        try std.testing.expect(anchor.key_usage.? & key_cert_sign != 0);
    }
    inline for (.{ Role.peer_certificate, Role.trust_anchor }) |role| {
        try std.testing.expectError(error.InvalidCertificate, parse_key_usage("\x03\x02\x07\x00", role));
        try std.testing.expectError(error.InvalidCertificate, parse_key_usage("\x03\x03\x00\x80\x01", role));
    }
}

test "certificate parser: bounded hostile bytes and fixture mutations never escape slices" {
    try std.testing.fuzz({}, fuzz_certificate, .{});
}

fn fuzz_certificate(_: void, smith: *std.testing.Smith) !void {
    var buffer: [bytes_max]u8 = undefined;
    var source: []const u8 = undefined;
    switch (smith.index(3)) {
        0 => source = try fixtures.create(test_options(), &buffer),
        1 => {
            const original = fuzz_profile(smith);
            @memcpy(buffer[0..original.len], original);
            source = buffer[0..original.len];
        },
        else => {
            source = buffer[0..smith.index(1025)];
            for (buffer[0..source.len]) |*byte| byte.* = smith.value(u8);
        },
    }
    for (0..smith.index(5)) |_| {
        if (source.len != 0) buffer[smith.index(source.len)] = smith.value(u8);
    }
    const parsed = parse(source) catch return;
    try expect_borrowed(source, parsed.tbs);
    try expect_borrowed(source, parsed.signature);
    switch (parsed.public_key) {
        .ed25519, .ecdsa_p256, .ecdsa_p384 => |bytes| try expect_borrowed(source, bytes),
        .rsa => |key| {
            try expect_borrowed(source, key.modulus);
            try expect_borrowed(source, key.exponent);
        },
    }
    try std.testing.expect(parsed.not_before_sec <= parsed.not_after_sec);
    try std.testing.expect(parsed.path_len == null or parsed.is_ca);
    try std.testing.expect(parsed.san.len <= source.len);
}

fn fuzz_profile(smith: *std.testing.Smith) []const u8 {
    const selected = smith.index(profile_names.len);
    inline for (profile_names, 0..) |name, index| {
        if (selected == index) return switch (smith.index(3)) {
            0 => profile_der(name, "root"),
            1 => profile_der(name, "issuer"),
            else => profile_der(name, "leaf"),
        };
    }
    return profile_der("p256", "leaf");
}

fn parse_test_algorithm(source: []const u8) !SignatureAlgorithm {
    try der.validate(source);
    return parse_algorithm(source, try der.read(source, 0));
}

test "certificate parser: signature algorithms enforce exact canonical parameters" {
    const ed = "\x30\x05\x06\x03\x2b\x65\x70";
    const ec = "\x30\x0a\x06\x08\x2a\x86\x48\xce\x3d\x04\x03\x02";
    const rsa_sha256 = "\x30\x0d\x06\x09\x2a\x86\x48\x86\xf7\x0d\x01\x01\x0b\x05\x00";
    try std.testing.expectEqual(SignatureAlgorithm.ed25519, try parse_test_algorithm(ed));
    try std.testing.expectEqual(SignatureAlgorithm.ecdsa_sha256, try parse_test_algorithm(ec));
    try std.testing.expectEqual(
        SignatureAlgorithm.rsa_pkcs1_sha256,
        try parse_test_algorithm(rsa_sha256),
    );
    const malformed = [_][]const u8{
        "\x30\x07\x06\x03\x2b\x65\x70\x05\x00",
        "\x30\x0c\x06\x08\x2a\x86\x48\xce\x3d\x04\x03\x02\x05\x00",
        "\x30\x0b\x06\x09\x2a\x86\x48\x86\xf7\x0d\x01\x01\x0b",
        "\x30\x0d\x06\x09\x2a\x86\x48\x86\xf7\x0d\x01\x01\x0b\x04\x00",
    };
    for (malformed) |encoded| {
        try std.testing.expectError(error.InvalidCertificate, parse_test_algorithm(encoded));
    }
    const pss = "\x30\x0d\x06\x09\x2a\x86\x48\x86\xf7\x0d\x01\x01\x0a\x05\x00";
    try std.testing.expectError(error.UnsupportedCertificateAlgorithm, parse_test_algorithm(pss));
}

fn parse_test_key(source: []const u8) !signature.Key {
    try der.validate(source);
    var result = Parsed{ .raw = source };
    try parse_public_key(source, try der.read(source, 0), &result);
    return result.public_key;
}

test "certificate parser: EC SPKI borrows canonical named curve and rejects point and parameters" {
    const prefix = "\x30\x59\x30\x13\x06\x07\x2a\x86\x48\xce\x3d\x02\x01" ++
        "\x06\x08\x2a\x86\x48\xce\x3d\x03\x01\x07\x03\x42\x00";
    const encoded = prefix ++ @embedFile("testing/signature_vectors/p256.key").*;
    const key = try parse_test_key(encoded);
    try std.testing.expectEqual(
        @intFromPtr(encoded.ptr) + prefix.len,
        @intFromPtr(key.ecdsa_p256.ptr),
    );
    var changed: [encoded.len]u8 = encoded.*;
    changed[prefix.len] = 2;
    try std.testing.expectError(error.InvalidPublicKey, parse_test_key(&changed));
    changed = encoded.*;
    changed[prefix.len - 4] = 8;
    try std.testing.expectError(error.UnsupportedCertificateAlgorithm, parse_test_key(&changed));
    changed = encoded.*;
    @memset(changed[prefix.len + 1 ..], 0);
    try std.testing.expectError(error.InvalidPublicKey, parse_test_key(&changed));
    const ed_null = "\x30\x2c\x30\x07\x06\x03\x2b\x65\x70\x05\x00\x03\x21\x00" ++
        @embedFile("testing/signature_vectors/ed25519.key").*;
    try std.testing.expectError(error.InvalidCertificate, parse_test_key(ed_null));
}

test "certificate parser: RSA inner DER rejects noncanonical signed extra and missing integers" {
    for ([_][]const u8{
        "\x30\x00",
        "\x30\x03\x02\x01\x01",
        "\x30\x06\x02\x01\x80\x02\x01\x03",
        "\x30\x07\x02\x02\x00\x01\x02\x01\x03",
        "\x30\x06\x02\x01\x01\x02\x01\x03\x00",
        "\x30\x09\x02\x01\x01\x02\x01\x03\x02\x01\x01",
    }) |encoded| {
        if (parse_rsa_key(encoded)) |_| return error.TestUnexpectedResult else |_| {}
    }
    const pss = "\x30\x32\x30\x0d\x06\x09\x2a\x86\x48\x86\xf7\x0d" ++
        "\x01\x01\x0a\x05\x00\x03\x21\x00" ++
        @embedFile("testing/signature_vectors/ed25519.key").*;
    try std.testing.expectError(error.UnsupportedCertificateAlgorithm, parse_test_key(pss));
}

test "certificate parser: ECDSA digest selection uses issuer curve independently" {
    const p256: signature.Key = .{ .ecdsa_p256 = &.{} };
    const p384: signature.Key = .{ .ecdsa_p384 = &.{} };
    try std.testing.expectEqual(
        signature.Algorithm.ecdsa_p256_sha384,
        try verification_algorithm(.ecdsa_sha384, p256),
    );
    try std.testing.expectEqual(
        signature.Algorithm.ecdsa_p384_sha256,
        try verification_algorithm(.ecdsa_sha256, p384),
    );
    try std.testing.expectError(
        error.AlgorithmKeyMismatch,
        verification_algorithm(.rsa_pkcs1_sha256, p256),
    );
}

fn expect_borrowed(source: []const u8, value: []const u8) !void {
    const start = @intFromPtr(source.ptr);
    const pointer = @intFromPtr(value.ptr);
    try std.testing.expect(pointer >= start);
    try std.testing.expect(pointer - start <= source.len);
    try std.testing.expect(value.len <= source.len - (pointer - start));
}

const profile_names = [_][]const u8{
    "p256",  "p384",   "rsa2048",   "rsa3072",     "rsa4096",     "ec_rsa", "rsa_ec",
    "ed_ec", "ed_rsa", "rsa_ec_ed", "p256_sha384", "p384_sha256",
};

fn profile_der(comptime name: []const u8, comptime role: []const u8) []const u8 {
    return @embedFile("testing/tls_profiles/" ++ name ++ "/" ++ role ++ ".der");
}

fn verify_profile_certificate(child: Parsed, issuer: Parsed) !void {
    try signature.verify(.{
        .algorithm = try verification_algorithm(child.signature_algorithm, issuer.public_key),
        .key = issuer.public_key,
        .message = child.tbs,
        .signature = child.signature,
    });
}

fn verify_profile(comptime name: []const u8) !void {
    const root = try parse(profile_der(name, "root"));
    const issuer = try parse(profile_der(name, "issuer"));
    const leaf = try parse(profile_der(name, "leaf"));
    try verify_profile_certificate(root, root);
    try verify_profile_certificate(issuer, root);
    try verify_profile_certificate(leaf, issuer);
    inline for (.{ root, issuer, leaf }) |parsed| {
        try expect_borrowed(parsed.raw, parsed.tbs);
        try expect_borrowed(parsed.raw, parsed.signature);
        switch (parsed.public_key) {
            .ed25519, .ecdsa_p256, .ecdsa_p384 => |bytes| try expect_borrowed(parsed.raw, bytes),
            .rsa => |key| {
                try expect_borrowed(parsed.raw, key.modulus);
                try expect_borrowed(parsed.raw, key.exponent);
            },
        }
    }
    try std.testing.expect(leaf.eku_present and leaf.server_auth and leaf.san.len != 0);
}

test "certificate parser: independent EC RSA mixed and crosshash profiles preserve borrowed DER" {
    inline for (profile_names) |name| try verify_profile(name);
}

test "certificate parser: inner and outer supported digest identifiers must match exactly" {
    inline for (.{ "p256", "rsa2048" }) |name| {
        const source = profile_der(name, "leaf");
        var buffer: [bytes_max]u8 = undefined;
        @memcpy(buffer[0..source.len], source);
        const changed = buffer[0..source.len];
        const root = try der.read(changed, 0);
        var certificate_cursor = Cursor.inside(changed, root);
        _ = try certificate_cursor.next();
        var algorithm = Cursor.inside(changed, try certificate_cursor.expect(0x30));
        const oid = try algorithm.expect(6);
        changed[oid.end - 1] += 1;
        try std.testing.expectError(error.CertificateAlgorithmMismatch, parse(changed));
    }
}

const ProfileStackCheck = struct {
    failure: ?anyerror = null,

    fn run(self: *ProfileStackCheck) void {
        self.check() catch |err| {
            self.failure = err;
        };
    }

    fn check(_: *ProfileStackCheck) !void {
        inline for (profile_names) |name| try verify_profile(name);
    }
};

test "certificate parser: independent profile parsing and verification fit a 256 KiB worker" {
    var task: ProfileStackCheck = .{};
    const worker = try std.Thread.spawn(
        .{ .stack_size = 256 * 1024 },
        ProfileStackCheck.run,
        .{&task},
    );
    worker.join();
    if (task.failure) |err| return err;
}

test "certificate parser: RSA SPKI strictly borrows raw integers and rejects 2049 bit modulus" {
    const prefix = "\x30\x82\x01\x22\x30\x0d\x06\x09\x2a\x86\x48\x86\xf7" ++
        "\x0d\x01\x01\x01\x05\x00\x03\x82\x01\x0f\x00\x30\x82\x01\x0a" ++
        "\x02\x82\x01\x01\x00";
    const encoded = prefix ++ @embedFile("testing/signature_vectors/rsa2048.modulus").* ++
        "\x02\x03\x01\x00\x01";
    const key = try parse_test_key(encoded);
    try std.testing.expectEqual(@as(usize, 256), key.rsa.modulus.len);
    try std.testing.expectEqual(@as(usize, 3), key.rsa.exponent.len);
    try expect_borrowed(encoded, key.rsa.modulus);
    try expect_borrowed(encoded, key.rsa.exponent);
    var changed: [encoded.len]u8 = encoded.*;
    changed[prefix.len - 1] = 1;
    try std.testing.expectError(error.UnsupportedRsaModulus, parse_test_key(&changed));
    changed = encoded.*;
    changed[encoded.len - 1] = 2;
    try std.testing.expectError(error.InvalidRsaExponent, parse_test_key(&changed));
    changed = encoded.*;
    changed[prefix.len + 255] &= 0xfe;
    try std.testing.expectError(error.InvalidPublicKey, parse_test_key(&changed));
}
