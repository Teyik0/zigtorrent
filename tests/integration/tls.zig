const std = @import("std");
const testing_io = @import("io_testing").io();
const context = @import("context.zig");
const fixtures = @import("certificate_fixtures");
const Io = std.Io;

const body = "tls payload verified\n";
const Mode = enum {
    fixed,
    fragmented,
    chunked,
    eof,
    truncated,
    abrupt,
    plaintext,
    tls12,
    cipher256,
};
const Options = struct {
    mode: Mode = .fixed,
    wrong_hostname: bool = false,
    wrong_root: bool = false,
    expired: bool = false,
    non_ca: bool = false,
    pem_roots: bool = false,
    expected_error: ?[]const u8 = null,
    rejected: bool = false,
};

fn certificate(test_context: *context.Context, name: []const u8, options: fixtures.Options) !void {
    var bytes: [fixtures.bytes_max]u8 = undefined;
    try test_context.write(name, try fixtures.create(options, &bytes));
}

fn initialize(test_context: *context.Context, options: Options) !void {
    try test_context.init();
    errdefer test_context.deinit();
    try certificate(test_context, "root.der", .{
        .subject = "root",
        .issuer = "root",
        .is_ca = true,
        .path_len = 1,
        .key_usage = 32,
        .subject_seed = @splat(if (options.wrong_root) @as(u8, 9) else @as(u8, 1)),
        .issuer_seed = @splat(if (options.wrong_root) @as(u8, 9) else @as(u8, 1)),
    });
    try certificate(test_context, "issuer.der", .{
        .subject = "issuer",
        .issuer = "root",
        .subject_seed = @splat(2),
        .issuer_seed = @splat(1),
        .is_ca = !options.non_ca,
        .path_len = if (options.non_ca) null else 0,
        .key_usage = if (options.non_ca) @as(u16, 1) else @as(u16, 32),
    });
    try certificate(test_context, "leaf.der", .{
        .subject = "localhost",
        .issuer = "issuer",
        .subject_seed = @splat(3),
        .issuer_seed = @splat(2),
        .key_usage = 1,
        .server_auth = true,
        .ip_address = if (options.wrong_hostname) "\x7f\x00\x00\x02" else "\x7f\x00\x00\x01",
        .not_before = if (options.expired) "200101000000Z" else "261001000000Z",
        .not_after = if (options.expired) "240101000000Z" else "301001000000Z",
    });
    if (options.pem_roots) try write_pem_roots(test_context);
}

fn write_pem_roots(test_context: *context.Context) !void {
    var output: [16384]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    for ([_]u8{ 9, 1 }) |seed| {
        var der: [fixtures.bytes_max]u8 = undefined;
        const bytes = try fixtures.create(.{
            .subject = "root",
            .issuer = "root",
            .is_ca = true,
            .path_len = 1,
            .key_usage = 32,
            .subject_seed = @splat(seed),
            .issuer_seed = @splat(seed),
        }, &der);
        var encoded: [std.base64.standard.Encoder.calcSize(fixtures.bytes_max)]u8 = undefined;
        const text = std.base64.standard.Encoder.encode(&encoded, bytes);
        try writer.writeAll("-----BEGIN CERTIFICATE-----\r\n");
        var offset: usize = 0;
        while (offset < text.len) {
            const end = @min(offset + 64, text.len);
            try writer.writeAll(text[offset..end]);
            try writer.writeAll("\r\n");
            offset = end;
        }
        try writer.writeAll("-----END CERTIFICATE-----\r\n\t\n");
    }
    try test_context.write("roots.pem", writer.buffered());
}

fn server(test_context: *context.Context, mode: Mode) !std.process.Child {
    var script_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const script_len = try Io.Dir.cwd().realPathFile(
        testing_io,
        "sdk/tests/tls_interop.ts",
        &script_buffer,
    );
    const script = script_buffer[0..script_len];
    return std.process.spawn(testing_io, .{
        .argv = &.{ "node", script, @tagName(mode), "leaf.der", "issuer.der", "root.der" },
        .cwd = .{ .dir = test_context.directory.dir },
        .stdin = .ignore,
        .stdout = .pipe,
        .stderr = .pipe,
    });
}

fn run(options: Options) !void {
    const io = testing_io;
    var test_context: context.Context = undefined;
    try initialize(&test_context, options);
    defer test_context.deinit();
    var child = try server(&test_context, options.mode);
    defer child.kill(io);
    var ready: [128]u8 = undefined;
    const address = try context.ready(&child, &ready);
    var url_buffer: [256]u8 = undefined;
    const url = try std.fmt.bufPrint(
        &url_buffer,
        "https://{f}/probe?value=a%2Bb",
        .{address},
    );
    const command = if (options.pem_roots) "tls-get-pem" else "tls-get";
    const roots = if (options.pem_roots) "roots.pem" else "root.der";
    const result = try test_context.invoke(&.{ command, url, roots, "3000" });
    if (result.term != .exited) {
        std.debug.print("TLS scenario {s} terminated {any}: {s}\n", .{
            @tagName(options.mode), result.term, result.stderr,
        });
    }
    if (options.rejected) {
        switch (result.term) {
            .exited => |code| try std.testing.expect(code != 0),
            else => return error.UnexpectedTermination,
        }
        try std.testing.expectEqual(@as(usize, 0), result.stdout.len);
        try std.testing.expect(result.stderr.len != 0);
    } else {
        try context.expect_result(result, options.expected_error);
        if (options.expected_error == null) {
            try std.testing.expectEqualStrings(body, result.stdout);
        } else try std.testing.expectEqual(@as(usize, 0), result.stdout.len);
    }
}

test "integration TLS: independent TLS13 server accepts X25519 AES128GCM Ed25519 client" {
    try run(.{});
}

test "integration TLS: explicit PEM bundle finds a second signing root without trust bypass" {
    try run(.{ .pem_roots = true });
}

test "integration TLS: malformed PEM trust fails before network and HTTP output" {
    const cases = [_]struct { source: []const u8, failure: []const u8 }{
        .{ .source = "", .failure = "EmptyPem" },
        .{
            .source = "-----BEGIN PRIVATE KEY-----\nMAA=\n-----END PRIVATE KEY-----",
            .failure = "UnsupportedPemLabel",
        },
        .{ .source = "-----BEGIN CERTIFICATE-----\nMAA=", .failure = "TruncatedPem" },
        .{
            .source = "-----BEGIN CERTIFICATE-----\nMAA=\n-----END CERTIFICATE-----",
            .failure = "InvalidCertificate",
        },
    };
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    for (cases) |case| {
        try test_context.write("roots.pem", case.source);
        const result = try test_context.invoke(&.{
            "tls-get-pem", "https://127.0.0.1:1/probe", "roots.pem", "100",
        });
        try context.expect_result(result, case.failure);
        try std.testing.expectEqual(@as(usize, 0), result.stdout.len);
    }
}

test "integration TLS: encrypted HTTP bytes can cross many records" {
    try run(.{ .mode = .fragmented });
}

test "integration TLS: chunked HTTP crosses authenticated records" {
    try run(.{ .mode = .chunked });
}

test "integration TLS: close delimited HTTP requires authenticated TLS closure" {
    try run(.{ .mode = .eof });
}

test "integration TLS: server identity mismatch fails before HTTP output" {
    try run(.{ .wrong_hostname = true, .expected_error = "CertificateHostMismatch" });
}

test "integration TLS: untrusted signing root fails before HTTP output" {
    try run(.{ .wrong_root = true, .expected_error = "CertificateSignatureInvalid" });
}

test "integration TLS: expired certificate fails against trusted wall clock" {
    try run(.{ .expired = true, .expected_error = "CertificateExpired" });
}

test "integration TLS: end entity issuer cannot authorize a forged server" {
    try run(.{ .non_ca = true, .expected_error = "CertificateAuthorityRequired" });
}

test "integration TLS: abrupt peer closure cannot become a successful HTTP response" {
    try run(.{ .mode = .abrupt, .rejected = true });
}

test "integration TLS: plaintext HTTP is never mistaken for TLS" {
    try run(.{ .mode = .plaintext, .rejected = true });
}

test "integration TLS: TLS12 only server cannot downgrade the client" {
    try run(.{ .mode = .tls12, .rejected = true });
}

test "integration TLS: unsupported TLS13 cipher cannot be accepted" {
    try run(.{ .mode = .cipher256, .rejected = true });
}

test "integration TLS: EOF delimited HTTP cannot succeed after unauthenticated truncation" {
    try run(.{ .mode = .truncated, .rejected = true });
}
