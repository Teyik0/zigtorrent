const std = @import("std");
const context = @import("context.zig");
const fixtures = @import("certificate_fixtures");

const root_options: fixtures.Options = .{
    .subject = "root",
    .issuer = "root",
    .subject_seed = @splat(1),
    .issuer_seed = @splat(1),
    .is_ca = true,
    .path_len = 1,
    .key_usage = 32,
};
const issuer_options: fixtures.Options = .{
    .subject = "issuer",
    .issuer = "root",
    .subject_seed = @splat(2),
    .issuer_seed = @splat(1),
    .is_ca = true,
    .path_len = 0,
    .key_usage = 32,
};
const leaf_options: fixtures.Options = .{
    .subject = "tracker.example",
    .issuer = "issuer",
    .subject_seed = @splat(3),
    .issuer_seed = @splat(2),
    .key_usage = 1,
    .server_auth = true,
    .dns_name = "tracker.example",
};
const Certificates = struct {
    root: fixtures.Options = root_options,
    issuer: fixtures.Options = issuer_options,
    leaf: fixtures.Options = leaf_options,
};

fn write_certificate(
    test_context: *context.Context,
    path: []const u8,
    options: fixtures.Options,
) !void {
    var bytes: [fixtures.bytes_max]u8 = undefined;
    try test_context.write(path, try fixtures.create(options, &bytes));
}

fn initialize(test_context: *context.Context, values: Certificates) !void {
    try test_context.init();
    errdefer test_context.deinit();
    try write_certificate(test_context, "root.der", values.root);
    try write_certificate(test_context, "issuer.der", values.issuer);
    try write_certificate(test_context, "leaf.der", values.leaf);
}

fn verify(
    test_context: *context.Context,
    hostname: []const u8,
    now_sec_text: []const u8,
) !ProcessResult {
    return test_context.invoke(&.{
        "verify-chain", hostname, now_sec_text, "root.der", "leaf.der", "issuer.der",
    });
}

const ProcessResult = @import("process.zig").Result;

fn expect(values: Certificates, expected_error: []const u8) !void {
    var test_context: context.Context = undefined;
    try initialize(&test_context, values);
    defer test_context.deinit();
    try context.expect_result(
        try verify(&test_context, "tracker.example", "1800000000"),
        expected_error,
    );
}

test "integration certificate: valid ordered chain returns exact profile and count" {
    var test_context: context.Context = undefined;
    try initialize(&test_context, .{});
    defer test_context.deinit();
    const result = try verify(&test_context, "tracker.example", "1800000000");
    try context.expect_result(result, null);
    try std.testing.expectEqualStrings(
        "certificate chain verified\nprofile: Ed25519 server\ncertificates: 2\n",
        result.stdout,
    );
}

test "integration certificate: directly trusted issuer verifies a one certificate path" {
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    try write_certificate(&test_context, "root.der", root_options);
    var leaf = leaf_options;
    leaf.issuer = "root";
    leaf.issuer_seed = @splat(1);
    try write_certificate(&test_context, "leaf.der", leaf);
    const result = try test_context.invoke(&.{
        "verify-chain", "tracker.example", "1800000000", "root.der", "leaf.der",
    });
    try context.expect_result(result, null);
    try std.testing.expectEqualStrings(
        "certificate chain verified\nprofile: Ed25519 server\ncertificates: 1\n",
        result.stdout,
    );
}

test "integration certificate: wrong server identity rejects a correctly signed chain" {
    var test_context: context.Context = undefined;
    try initialize(&test_context, .{});
    defer test_context.deinit();
    try context.expect_result(
        try verify(&test_context, "other.example", "1800000000"),
        "CertificateHostMismatch",
    );
}

test "integration certificate: expired leaf fails at the caller supplied time" {
    var test_context: context.Context = undefined;
    try initialize(&test_context, .{});
    defer test_context.deinit();
    try context.expect_result(
        try verify(&test_context, "tracker.example", "2000000000"),
        "CertificateExpired",
    );
}

test "integration certificate: end entity cannot authorize a forged server descendant" {
    var values: Certificates = .{};
    values.issuer.is_ca = false;
    values.issuer.path_len = null;
    values.issuer.key_usage = 1;
    try expect(values, "CertificateAuthorityRequired");
}

test "integration certificate: root path limit bounds the intermediate authority count" {
    var values: Certificates = .{};
    values.root.path_len = 0;
    try expect(values, "CertificatePathTooLong");
}

test "integration certificate: unknown critical extension is never silently ignored" {
    var values: Certificates = .{};
    values.leaf.extra_extension = .{
        .oid = "\x2a\x03",
        .critical = true,
        .value = "\x05\x00",
    };
    try expect(values, "UnsupportedCriticalCertificateExtension");
}

test "integration certificate: truncated DER is rejected with an explicit parser error" {
    var test_context: context.Context = undefined;
    try initialize(&test_context, .{});
    defer test_context.deinit();
    var bytes: [fixtures.bytes_max]u8 = undefined;
    const leaf = try fixtures.create(leaf_options, &bytes);
    try test_context.write("leaf.der", leaf[0 .. leaf.len - 1]);
    try context.expect_result(
        try verify(&test_context, "tracker.example", "1800000000"),
        "InvalidDer",
    );
}

test "integration certificate: oversized certificate is rejected before parsing" {
    var test_context: context.Context = undefined;
    try initialize(&test_context, .{});
    defer test_context.deinit();
    const bytes: [16385]u8 = @splat(0);
    try test_context.write("leaf.der", &bytes);
    try context.expect_result(
        try verify(&test_context, "tracker.example", "1800000000"),
        "CertificateInputTooLarge",
    );
}

test "integration certificate: modified signature does not authorize otherwise valid fields" {
    var test_context: context.Context = undefined;
    try initialize(&test_context, .{});
    defer test_context.deinit();
    var bytes: [fixtures.bytes_max]u8 = undefined;
    const leaf = try fixtures.create(leaf_options, &bytes);
    bytes[leaf.len - 1] ^= 1;
    try test_context.write("leaf.der", leaf);
    try context.expect_result(
        try verify(&test_context, "tracker.example", "1800000000"),
        "CertificateSignatureInvalid",
    );
}

test "integration certificate: unrelated trust anchor never authorizes the chain" {
    var values: Certificates = .{};
    values.root.subject = "unrelated root";
    values.root.issuer = "unrelated root";
    values.root.subject_seed = @splat(4);
    values.root.issuer_seed = @splat(4);
    try expect(values, "CertificateUntrusted");
}

test "integration certificate: client only purpose cannot be used by a server" {
    var values: Certificates = .{};
    values.leaf.server_auth = false;
    try expect(values, "CertificatePurposeInvalid");
}

test "integration certificate: common name does not replace a missing subject alternative name" {
    var values: Certificates = .{};
    values.leaf.dns_name = null;
    try expect(values, "CertificateHostMismatch");
}
