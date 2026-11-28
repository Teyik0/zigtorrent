const std = @import("std");
const Ed25519 = std.crypto.sign.Ed25519;
const Writer = std.Io.Writer;

pub const bytes_max = 4096;
const algorithm = "\x30\x05\x06\x03\x2b\x65\x70";

pub const ExtraExtension = struct {
    oid: []const u8,
    critical: bool = false,
    value: []const u8,
};

pub const Options = struct {
    subject: []const u8,
    issuer: []const u8,
    subject_seed: [32]u8,
    issuer_seed: [32]u8,
    is_ca: bool = false,
    include_basic_constraints: bool = true,
    path_len: ?u32 = null,
    key_usage: ?u16 = null,
    server_auth: ?bool = null,
    dns_name: ?[]const u8 = null,
    san_critical: bool = false,
    ip_address: ?[]const u8 = null,
    not_before: []const u8 = "261001000000Z",
    not_after: []const u8 = "301001000000Z",
    extra_extension: ?ExtraExtension = null,
};

pub fn create(options: Options, output: []u8) ![]const u8 {
    var tbs_buffer: [bytes_max]u8 = undefined;
    const tbs = try create_tbs(options, &tbs_buffer);
    const issuer = try Ed25519.KeyPair.generateDeterministic(options.issuer_seed);
    const signature = try issuer.sign(tbs, null);
    var content: [bytes_max]u8 = undefined;
    var writer: Writer = .fixed(&content);
    try writer.writeAll(tbs);
    try writer.writeAll(algorithm);
    var signature_bits: [65]u8 = undefined;
    signature_bits[0] = 0;
    signature_bits[1..].* = signature.toBytes();
    try append(&writer, 3, &signature_bits);
    return wrap(output, 0x30, writer.buffered());
}

fn create_tbs(options: Options, output: []u8) ![]const u8 {
    const subject = try Ed25519.KeyPair.generateDeterministic(options.subject_seed);
    var content: [bytes_max]u8 = undefined;
    var writer: Writer = .fixed(&content);
    try writer.writeAll("\xa0\x03\x02\x01\x02\x02\x01\x01");
    try writer.writeAll(algorithm);
    var scratch: [1024]u8 = undefined;
    try writer.writeAll(try name(options.issuer, &scratch));
    try writer.writeAll(try validity(options, &scratch));
    try writer.writeAll(try name(options.subject, &scratch));
    try writer.writeAll(try public_key(subject.public_key.toBytes(), &scratch));
    try writer.writeAll(try extensions(options, &scratch));
    return wrap(output, 0x30, writer.buffered());
}

fn append(writer: *Writer, tag: u8, value: []const u8) !void {
    if (value.len > bytes_max) return error.InputTooLarge;
    try writer.writeByte(tag);
    if (value.len < 128) {
        try writer.writeByte(@intCast(value.len));
    } else if (value.len <= 255) {
        try writer.writeAll(&.{ 0x81, @intCast(value.len) });
    } else {
        try writer.writeAll(&.{ 0x82, @intCast(value.len >> 8), @truncate(value.len) });
    }
    try writer.writeAll(value);
}

fn wrap(output: []u8, tag: u8, value: []const u8) ![]const u8 {
    var writer: Writer = .fixed(output);
    try append(&writer, tag, value);
    return writer.buffered();
}

fn name(common_name: []const u8, output: []u8) ![]const u8 {
    if (common_name.len == 0) return wrap(output, 0x30, &.{});
    if (common_name.len > 255) return error.InvalidName;
    var content: [512]u8 = undefined;
    var writer: Writer = .fixed(&content);
    try append(&writer, 6, "\x55\x04\x03");
    try append(&writer, 0x0c, common_name);
    var pair: [512]u8 = undefined;
    const sequence = try wrap(&pair, 0x30, writer.buffered());
    var set: [512]u8 = undefined;
    return wrap(output, 0x30, try wrap(&set, 0x31, sequence));
}

fn validity(options: Options, output: []u8) ![]const u8 {
    var content: [64]u8 = undefined;
    var writer: Writer = .fixed(&content);
    try time(&writer, options.not_before);
    try time(&writer, options.not_after);
    return wrap(output, 0x30, writer.buffered());
}

fn time(writer: *Writer, source: []const u8) !void {
    const tag: u8 = switch (source.len) {
        13 => 0x17,
        15 => 0x18,
        else => return error.InvalidTime,
    };
    try append(writer, tag, source);
}

fn public_key(bytes: [32]u8, output: []u8) ![]const u8 {
    var content: [64]u8 = undefined;
    var writer: Writer = .fixed(&content);
    try writer.writeAll(algorithm);
    var bits: [33]u8 = undefined;
    bits[0] = 0;
    bits[1..].* = bytes;
    try append(&writer, 3, &bits);
    return wrap(output, 0x30, writer.buffered());
}

fn extensions(options: Options, output: []u8) ![]const u8 {
    var content: [1024]u8 = undefined;
    var writer: Writer = .fixed(&content);
    var scratch: [512]u8 = undefined;
    if (options.include_basic_constraints) {
        try extension(&writer, .{
            .oid = "\x55\x1d\x13",
            .critical = true,
            .value = try basic_constraints(options, &scratch),
        });
    }
    if (options.key_usage) |usage| {
        try extension(&writer, .{
            .oid = "\x55\x1d\x0f",
            .critical = true,
            .value = try key_usage(usage, &scratch),
        });
    }
    if (options.server_auth) |server_auth| {
        const oid = if (server_auth)
            "\x2b\x06\x01\x05\x05\x07\x03\x01"
        else
            "\x2b\x06\x01\x05\x05\x07\x03\x02";
        var oid_buffer: [32]u8 = undefined;
        try extension(&writer, .{
            .oid = "\x55\x1d\x25",
            .value = try wrap(&scratch, 0x30, try wrap(&oid_buffer, 6, oid)),
        });
    }
    if (options.dns_name != null or options.ip_address != null) {
        try extension(&writer, .{
            .oid = "\x55\x1d\x11",
            .critical = options.san_critical,
            .value = try names(options, &scratch),
        });
    }
    if (options.extra_extension) |extra| try extension(&writer, extra);
    var sequence: [1024]u8 = undefined;
    return wrap(output, 0xa3, try wrap(&sequence, 0x30, writer.buffered()));
}

fn extension(writer: *Writer, value: ExtraExtension) !void {
    var content: [512]u8 = undefined;
    var encoded: Writer = .fixed(&content);
    try append(&encoded, 6, value.oid);
    if (value.critical) try append(&encoded, 1, &.{0xff});
    try append(&encoded, 4, value.value);
    try append(writer, 0x30, encoded.buffered());
}

fn basic_constraints(options: Options, output: []u8) ![]const u8 {
    var content: [16]u8 = undefined;
    var writer: Writer = .fixed(&content);
    if (options.is_ca) try append(&writer, 1, &.{0xff});
    if (options.path_len) |length| {
        var integer: [5]u8 = @splat(0);
        std.mem.writeInt(u32, integer[1..5], length, .big);
        var first: usize = 0;
        while (first < 4 and integer[first] == 0 and integer[first + 1] < 128) first += 1;
        try append(&writer, 2, integer[first..]);
    }
    return wrap(output, 0x30, writer.buffered());
}

fn key_usage(usage: u16, output: []u8) ![]const u8 {
    if (usage == 0 or usage > 511) return error.InvalidKeyUsage;
    const significant: u16 = 16 - @clz(usage);
    const length: usize = if (significant > 8) 2 else 1;
    var bits: [3]u8 = undefined;
    bits[0] = @intCast(length * 8 - significant);
    bits[1] = @bitReverse(@as(u8, @truncate(usage)));
    bits[2] = @bitReverse(@as(u8, @truncate(usage >> 8)));
    return wrap(output, 3, bits[0 .. length + 1]);
}

fn names(options: Options, output: []u8) ![]const u8 {
    var content: [512]u8 = undefined;
    var writer: Writer = .fixed(&content);
    if (options.dns_name) |dns| {
        if (dns.len == 0 or dns.len > 253) return error.InvalidName;
        try append(&writer, 0x82, dns);
    }
    if (options.ip_address) |ip| {
        if (ip.len != 4 and ip.len != 16) return error.InvalidIpAddress;
        try append(&writer, 0x87, ip);
    }
    return wrap(output, 0x30, writer.buffered());
}

test "certificate fixtures: deterministic DER contains a verifiable Ed25519 signature" {
    var first: [bytes_max]u8 = undefined;
    var second: [bytes_max]u8 = undefined;
    const options: Options = .{
        .subject = "tracker.test",
        .issuer = "test root",
        .subject_seed = @splat(1),
        .issuer_seed = @splat(2),
        .key_usage = 1,
        .server_auth = true,
        .dns_name = "tracker.test",
    };
    const certificate = try create(options, &first);
    try std.testing.expectEqualSlices(u8, certificate, try create(options, &second));
    const parsed = try (std.crypto.Certificate{ .buffer = certificate, .index = 0 }).parse();
    const issuer = try Ed25519.KeyPair.generateDeterministic(options.issuer_seed);
    const signature = Ed25519.Signature.fromBytes(parsed.signature()[0..64].*);
    try signature.verify(parsed.message(), issuer.public_key);
    try parsed.verifyHostName("tracker.test");
}

test "certificate fixtures: bounded buffers times key usage and IP lengths reject" {
    var output: [bytes_max]u8 = undefined;
    var options: Options = .{
        .subject = "root",
        .issuer = "root",
        .subject_seed = @splat(1),
        .issuer_seed = @splat(1),
        .is_ca = true,
        .path_len = std.math.maxInt(u32),
        .key_usage = 32,
    };
    _ = try create(options, &output);
    try std.testing.expectError(error.WriteFailed, create(options, output[0..10]));
    options.key_usage = 0;
    try std.testing.expectError(error.InvalidKeyUsage, create(options, &output));
    options.key_usage = null;
    options.ip_address = &.{ 1, 2, 3 };
    try std.testing.expectError(error.InvalidIpAddress, create(options, &output));
    options.ip_address = null;
    options.not_after = "bad";
    try std.testing.expectError(error.InvalidTime, create(options, &output));
}
