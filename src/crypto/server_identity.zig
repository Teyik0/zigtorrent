const std = @import("std");
const der = @import("der.zig");

pub const san_bytes_max = 4096;
pub const names_max = 64;
pub const hostname_bytes_max = 253;

const Reference = union(enum) { dns: []const u8, ip4: [4]u8, ip6: [16]u8 };

pub fn verify(san: []const u8, hostname: []const u8) !void {
    const reference = try parse_reference(hostname);
    if (san.len == 0) return error.CertificateHostMismatch;
    if (san.len > san_bytes_max) return error.CertificateNamesTooLarge;
    try der.validate(san);
    const sequence = try der.read(san, 0);
    if (sequence.tag != 0x30 or sequence.end != san.len or
        sequence.content_start == sequence.end) return error.InvalidCertificateName;
    var offset = sequence.content_start;
    var count: usize = 0;
    var matched = false;
    while (offset < sequence.end) {
        if (count == names_max) return error.TooManyCertificateNames;
        const name = try der.read(san, offset);
        if (name.end > sequence.end) return error.InvalidCertificateName;
        matched = try match_name(san, name, reference) or matched;
        offset = name.end;
        count += 1;
    }
    if (!matched) return error.CertificateHostMismatch;
}

fn parse_reference(source: []const u8) !Reference {
    if (source.len == 0 or source.len > hostname_bytes_max) return error.InvalidHostName;
    const hostname = without_final_dot(source);
    if (hostname.len == 0) return error.InvalidHostName;
    if (std.Io.net.Ip4Address.parse(hostname, 0)) |ip| {
        return .{ .ip4 = ip.bytes };
    } else |_| {}
    if (std.mem.indexOfScalar(u8, hostname, ':') != null) {
        const ip = std.Io.net.Ip6Address.parse(hostname, 0) catch return error.InvalidHostName;
        return .{ .ip6 = ip.bytes };
    }
    var numeric = true;
    for (hostname) |byte| numeric = numeric and (std.ascii.isDigit(byte) or byte == '.');
    if (numeric and std.mem.indexOfScalar(u8, hostname, '.') != null) {
        return error.InvalidHostName;
    }
    validate_dns(hostname, false) catch return error.InvalidHostName;
    return .{ .dns = hostname };
}

fn without_final_dot(source: []const u8) []const u8 {
    if (source.len != 0 and source[source.len - 1] == '.') return source[0 .. source.len - 1];
    return source;
}

fn validate_dns(source: []const u8, wildcard_allowed: bool) !void {
    if (source.len == 0 or source.len > hostname_bytes_max) return error.InvalidCertificateName;
    var labels = std.mem.splitScalar(u8, source, '.');
    var first = true;
    while (labels.next()) |label| {
        if (label.len == 0 or label.len > 63) return error.InvalidCertificateName;
        if (first and wildcard_allowed and std.mem.eql(u8, label, "*")) {
            if (source.len < 3 or source[1] != '.') return error.InvalidCertificateName;
        } else {
            if (label[0] == '-' or label[label.len - 1] == '-') return error.InvalidCertificateName;
            for (label) |byte| {
                if (!std.ascii.isAlphanumeric(byte) and byte != '-') {
                    return error.InvalidCertificateName;
                }
            }
        }
        first = false;
    }
}

fn match_dns(reference: []const u8, presented: []const u8) bool {
    if (std.ascii.eqlIgnoreCase(reference, presented)) return true;
    if (!std.mem.startsWith(u8, presented, "*.")) return false;
    const dot = std.mem.indexOfScalar(u8, reference, '.') orelse return false;
    return dot != 0 and std.ascii.eqlIgnoreCase(reference[dot + 1 ..], presented[2..]);
}

fn match_name(source: []const u8, name: der.Element, reference: Reference) !bool {
    const value = source[name.content_start..name.end];
    switch (name.tag) {
        0x82 => {
            const dns = without_final_dot(value);
            try validate_dns(dns, true);
            return reference == .dns and match_dns(reference.dns, dns);
        },
        0x87 => {
            if (value.len != 4 and value.len != 16) return error.InvalidCertificateName;
            return switch (reference) {
                .ip4 => |bytes| std.mem.eql(u8, &bytes, value),
                .ip6 => |bytes| std.mem.eql(u8, &bytes, value),
                .dns => false,
            };
        },
        0x81, 0x86 => try validate_ia5(value),
        0xa0 => try validate_other_name(source, name),
        0xa3, 0xa5 => if (value.len == 0) return error.InvalidCertificateName,
        0xa4 => try validate_directory_name(source, name),
        0x88 => try validate_oid(value),
        else => return error.InvalidCertificateName,
    }
    return false;
}

fn validate_ia5(value: []const u8) !void {
    if (value.len == 0) return error.InvalidCertificateName;
    for (value) |byte| if (byte < 33 or byte > 126) return error.InvalidCertificateName;
}

fn validate_other_name(source: []const u8, name: der.Element) !void {
    if (name.content_start == name.end) return error.InvalidCertificateName;
    const oid = try der.read(source, name.content_start);
    if (oid.tag != 6 or oid.end >= name.end) return error.InvalidCertificateName;
    const explicit = try der.read(source, oid.end);
    if (explicit.tag != 0xa0 or explicit.end != name.end or
        explicit.content_start == explicit.end) return error.InvalidCertificateName;
    const value = try der.read(source, explicit.content_start);
    if (value.end != explicit.end) return error.InvalidCertificateName;
}

fn validate_directory_name(source: []const u8, name: der.Element) !void {
    if (name.content_start == name.end) return error.InvalidCertificateName;
    const value = try der.read(source, name.content_start);
    if (value.tag != 0x30 or value.end != name.end) return error.InvalidCertificateName;
}

fn validate_oid(value: []const u8) !void {
    if (value.len == 0 or value.len > 128) return error.InvalidCertificateName;
    var beginning = true;
    for (value) |byte| {
        if (beginning and byte == 0x80) return error.InvalidCertificateName;
        beginning = byte & 0x80 == 0;
    }
    if (!beginning) return error.InvalidCertificateName;
}

const Name = struct { tag: u8, value: []const u8 };

fn encode_names(names: []const Name, output: []u8) ![]const u8 {
    if (output.len < 4) return error.BufferTooSmall;
    var writer: std.Io.Writer = .fixed(output[4..]);
    for (names) |name| {
        try writer.writeByte(name.tag);
        try encode_length(&writer, name.value.len);
        try writer.writeAll(name.value);
    }
    const length = writer.end;
    var header: [4]u8 = undefined;
    var prefix: std.Io.Writer = .fixed(&header);
    try prefix.writeByte(0x30);
    try encode_length(&prefix, length);
    @memmove(output[prefix.end..][0..length], output[4..][0..length]);
    @memcpy(output[0..prefix.end], prefix.buffered());
    return output[0 .. prefix.end + length];
}

fn encode_length(writer: *std.Io.Writer, length: usize) !void {
    if (length < 128) return writer.writeByte(@intCast(length));
    if (length > 65535) return error.BufferTooSmall;
    if (length < 256) {
        try writer.writeByte(0x81);
        return writer.writeByte(@intCast(length));
    }
    try writer.writeByte(0x82);
    try writer.writeByte(@intCast(length >> 8));
    try writer.writeByte(@intCast(length & 255));
}

test "server identity: DNS case wildcard final dot and punycode match only DNS SAN" {
    var output: [512]u8 = undefined;
    const names = try encode_names(&.{
        .{ .tag = 0x82, .value = "Exact.Example" },
        .{ .tag = 0x82, .value = "*.example.com" },
        .{ .tag = 0x82, .value = "xn--bcher-kva.example" },
    }, &output);
    try verify(names, "EXACT.example.");
    try verify(names, "a.example.com");
    try verify(names, "XN--BCHER-KVA.example");
    try std.testing.expectError(error.CertificateHostMismatch, verify(names, "example.com"));
    try std.testing.expectError(error.CertificateHostMismatch, verify(names, "a.b.example.com"));
    try std.testing.expectError(
        error.CertificateHostMismatch,
        verify(names, "exact.other.example"),
    );
    try std.testing.expectError(error.CertificateHostMismatch, verify("", "exact.example"));
}

test "server identity: numeric references require exact binary IP SAN" {
    var output: [256]u8 = undefined;
    const dns = try encode_names(&.{.{ .tag = 0x82, .value = "127.0.0.1" }}, &output);
    try std.testing.expectError(error.CertificateHostMismatch, verify(dns, "127.0.0.1"));
    const names = try encode_names(&.{
        .{ .tag = 0x87, .value = &.{ 127, 0, 0, 1 } },
        .{ .tag = 0x87, .value = &.{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1 } },
    }, &output);
    try verify(names, "127.0.0.1");
    try verify(names, "0:0:0:0:0:0:0:1");
    try std.testing.expectError(error.CertificateHostMismatch, verify(names, "127.0.0.2"));
    try std.testing.expectError(error.CertificateHostMismatch, verify(names, "localhost"));
    try std.testing.expectError(error.InvalidHostName, verify(names, "999.0.0.1"));
}

test "server identity: malformed names after a match cannot bypass full SAN validation" {
    var output: [512]u8 = undefined;
    const invalid = [_]Name{
        .{ .tag = 0x82, .value = "f*.example.com" },
        .{ .tag = 0x82, .value = "a.*.example.com" },
        .{ .tag = 0x82, .value = "a..example.com" },
        .{ .tag = 0x82, .value = "a_b.example.com" },
        .{ .tag = 0x82, .value = "bad\x00.example" },
        .{ .tag = 0x82, .value = "bücher.example" },
        .{ .tag = 0x87, .value = "bad" },
        .{ .tag = 0x83, .value = "bad" },
        .{ .tag = 0x88, .value = &.{0x80} },
        .{ .tag = 0xa0, .value = "" },
    };
    for (invalid) |entry| {
        const names = try encode_names(
            &.{ .{ .tag = 0x82, .value = "ok.example" }, entry },
            &output,
        );
        if (verify(names, "ok.example")) |_| return error.TestUnexpectedResult else |_| {}
    }
}

test "server identity: irrelevant valid GeneralNames do not provide HTTPS identities" {
    var output: [256]u8 = undefined;
    const names = try encode_names(&.{
        .{ .tag = 0x86, .value = "https://service.example" },
        .{ .tag = 0x81, .value = "user@service.example" },
        .{ .tag = 0x88, .value = &.{ 0x2b, 0x06, 0x01 } },
        .{ .tag = 0xa4, .value = &.{ 0x30, 0 } },
        .{ .tag = 0xa0, .value = &.{ 6, 3, 0x2b, 6, 1, 0xa0, 3, 0x0c, 1, 'a' } },
    }, &output);
    try std.testing.expectError(error.CertificateHostMismatch, verify(names, "service.example"));
}

test "server identity: bounded names lengths truncations and reference syntax reject" {
    var output: [san_bytes_max + 8]u8 = undefined;
    var names: [names_max + 1]Name = @splat(.{ .tag = 0x82, .value = "x.example" });
    const encoded = try encode_names(&names, &output);
    try std.testing.expectError(error.TooManyCertificateNames, verify(encoded, "x.example"));
    const valid = try encode_names(names[0..1], &output);
    for (0..valid.len) |length| {
        if (verify(valid[0..length], "x.example")) |_| return error.TestUnexpectedResult else |_| {}
    }
    const bad_hosts = [_][]const u8{
        "", ".", "x..example", "_bad.example", "*.example", "bad\x00name",
    };
    for (bad_hosts) |host| {
        try std.testing.expectError(error.InvalidHostName, verify(valid, host));
    }
    var large: [hostname_bytes_max + 1]u8 = @splat('a');
    try std.testing.expectError(error.InvalidHostName, verify(valid, &large));
    try std.testing.expectError(error.CertificateNamesTooLarge, verify(&output, "x.example"));
}

test "server identity: bounded hostile SAN and hostname fuzz never accepts absent matches" {
    try std.testing.fuzz({}, fuzz_identity, .{});
}

fn fuzz_identity(_: void, smith: *std.testing.Smith) !void {
    var bytes: [512]u8 = undefined;
    const length = smith.index(bytes.len + 1);
    for (bytes[0..length]) |*byte| byte.* = smith.value(u8);
    var host: [64]u8 = undefined;
    const host_len = smith.index(host.len + 1);
    for (host[0..host_len]) |*byte| byte.* = smith.value(u8);
    verify(bytes[0..length], host[0..host_len]) catch {};
    const label_len = 1 + smith.index(31);
    @memset(host[0..label_len], 'a');
    @memcpy(host[label_len..][0..8], ".example");
    var output: [256]u8 = undefined;
    const names = try encode_names(
        &.{.{ .tag = 0x82, .value = host[0 .. label_len + 8] }},
        &output,
    );
    try verify(names, host[0 .. label_len + 8]);
    try std.testing.expectError(
        error.CertificateHostMismatch,
        verify(names, "not-a-match.invalid"),
    );
}
