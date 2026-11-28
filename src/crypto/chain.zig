const std = @import("std");
const certificate = @import("certificate.zig");
const identity = @import("server_identity.zig");
const signature = @import("signature.zig");
const Ed25519 = std.crypto.sign.Ed25519;

test "certificate chain: captured public empty subject authenticates only its signed identity" {
    const leaf = @embedFile("testing/public_chains/letsencrypt-x1-certificate-0.der");
    const first = @embedFile("testing/public_chains/letsencrypt-x1-certificate-1.der");
    const second = @embedFile("testing/public_chains/letsencrypt-x1-certificate-2.der");
    const root = @embedFile("testing/public_chains/letsencrypt-x1-root.der");
    const source = leaf.* ++ first.* ++ second.*;
    const spans = [_]Span{
        .{ .start = 0, .end = leaf.len },
        .{ .start = leaf.len, .end = leaf.len + first.len },
        .{ .start = leaf.len + first.len, .end = source.len },
    };
    var workspace: Workspace = undefined;
    var options: Options = .{
        .chain = .{ .bytes = &source, .spans = &spans },
        .roots = .{ .bytes = root, .spans = &.{.{ .start = 0, .end = root.len }} },
        .hostname = "valid.x1.test-certs.letsencrypt.org",
        .now_sec = 1793796080,
    };
    const verified = try verify(options, &workspace);
    try std.testing.expectEqual(@as(u8, 3), verified.chain_len);
    try std.testing.expectEqualSlices(u8, "\x30\x00", workspace.certificates[0].subject);
    options.hostname = "untrusted.invalid";
    try std.testing.expectError(error.CertificateHostMismatch, verify(options, &workspace));
    options.hostname = "valid.x1.test-certs.letsencrypt.org";
    options.now_sec = 2000000000;
    try std.testing.expectError(error.CertificateExpired, verify(options, &workspace));
    options.now_sec = 1793796080;
    var changed: [source.len]u8 = source;
    changed[leaf.len - 1] ^= 1;
    options.chain.bytes = &changed;
    try std.testing.expectError(error.CertificateSignatureInvalid, verify(options, &workspace));
}

pub const chain_max = 8;
pub const roots_max = 256;
pub const certificate_bytes_max = 16384;
pub const Span = struct { start: u32, end: u32 };
pub const Certificates = struct { bytes: []const u8, spans: []const Span };
pub const Options = struct {
    chain: Certificates,
    roots: Certificates,
    hostname: []const u8,
    now_sec: u64,
    hostname_required: bool = true,
    server_purpose_required: bool = true,
};
pub const Verified = struct { public_key: signature.Key, chain_len: u8, anchor_index: u8 };
pub const Workspace = struct { certificates: [chain_max]certificate.Parsed };

pub fn verify(options: Options, workspace: *Workspace) !Verified {
    try validate_collection(options.chain, chain_max);
    try validate_collection(options.roots, roots_max);
    var path = options;
    path.chain = try peer_path(options);
    const count = path.chain.spans.len;
    for (path.chain.spans, 0..) |span, index| {
        const bytes = options.chain.bytes[span.start..span.end];
        workspace.certificates[index] = try parse_certificate(bytes);
        try validate_public_key(workspace.certificates[index].public_key);
        try valid_time(workspace.certificates[index], options.now_sec);
        if (options.server_purpose_required) try server_purpose(workspace.certificates[index]);
    }
    const leaf = workspace.certificates[0];
    if (leaf.is_ca) return error.CertificateServerIsAuthority;
    if (leaf.key_usage) |usage| {
        if (usage & 1 == 0 or usage & (@as(u16, 1) << 5) != 0) {
            return error.CertificateKeyUsageInvalid;
        }
    }
    if (options.hostname_required) try identity.verify(leaf.san, options.hostname);
    for (1..count) |index| {
        const issuer = workspace.certificates[index];
        try authority(issuer, ca_below(workspace, index));
        try signed_by(workspace.certificates[index - 1], issuer);
    }
    const anchor = try trusted_root(path, workspace);
    return .{ .public_key = leaf.public_key, .chain_len = @intCast(count), .anchor_index = anchor };
}

fn peer_path(options: Options) !Certificates {
    const chain = options.chain;
    for (chain.spans, 0..) |span, index| {
        const bytes = chain.bytes[span.start..span.end];
        for (chain.spans[0..index]) |previous| {
            if (std.mem.eql(u8, bytes, chain.bytes[previous.start..previous.end]))
                return error.CertificateChainLoop;
        }
    }
    if (chain.spans.len == 1) return chain;
    const last = chain.spans[chain.spans.len - 1];
    const bytes = chain.bytes[last.start..last.end];
    for (options.roots.spans) |root| {
        if (std.mem.eql(u8, bytes, options.roots.bytes[root.start..root.end])) {
            return .{ .bytes = chain.bytes, .spans = chain.spans[0 .. chain.spans.len - 1] };
        }
    }
    return chain;
}

fn validate_collection(values: Certificates, count_max: usize) !void {
    if (values.spans.len == 0) return error.CertificateChainEmpty;
    if (values.spans.len > count_max) return error.TooManyCertificates;
    if (values.bytes.len > count_max * certificate_bytes_max) return error.CertificateInputTooLarge;
    for (values.spans) |span| {
        if (span.start >= span.end or span.end > values.bytes.len) {
            return error.InvalidCertificateSpan;
        }
        if (span.end - span.start > certificate_bytes_max) return error.CertificateInputTooLarge;
    }
}

fn valid_time(parsed: anytype, now_sec: u64) !void {
    if (now_sec < parsed.not_before_sec) return error.CertificateNotYetValid;
    if (now_sec > parsed.not_after_sec) return error.CertificateExpired;
}

fn server_purpose(parsed: anytype) !void {
    if (parsed.eku_present and !parsed.server_auth) return error.CertificatePurposeInvalid;
}

fn authority(parsed: anytype, below: u32) !void {
    if (!parsed.basic_constraints_present or !parsed.is_ca) {
        return error.CertificateAuthorityRequired;
    }
    if (parsed.key_usage) |usage| {
        if (usage & (@as(u16, 1) << 5) == 0) return error.CertificateKeyUsageInvalid;
    }
    if (parsed.path_len) |limit| {
        if (below > limit) return error.CertificatePathTooLong;
    }
}

fn ca_below(workspace: *const Workspace, end: usize) u32 {
    if (end <= 1) return 0;
    var count: u32 = 0;
    for (workspace.certificates[1..end]) |parsed| {
        if (!std.mem.eql(u8, parsed.issuer, parsed.subject)) count += 1;
    }
    return count;
}

fn parse_certificate(bytes: []const u8) !certificate.Parsed {
    return certificate.parse(bytes) catch |err| signature_failure(err);
}

fn validate_public_key(key: signature.Key) !void {
    signature.validate_key(key) catch |err| return signature_failure(err);
}

fn signed_by(subject: certificate.Parsed, issuer: anytype) !void {
    if (!std.mem.eql(u8, subject.issuer, issuer.subject)) return error.CertificateIssuerMismatch;
    const algorithm = certificate.verification_algorithm(
        subject.signature_algorithm,
        issuer.public_key,
    ) catch |err| return signature_failure(err);
    signature.verify(.{
        .algorithm = algorithm,
        .key = issuer.public_key,
        .message = subject.tbs,
        .signature = subject.signature,
    }) catch |err| return signature_failure(err);
}

fn signature_failure(failure: anyerror) anyerror {
    return switch (failure) {
        error.InvalidPublicKey, error.InvalidRsaExponent => error.CertificatePublicKeyInvalid,
        error.AlgorithmKeyMismatch,
        error.UnsupportedRsaModulus,
        => error.UnsupportedCertificateAlgorithm,
        error.InvalidSignatureEncoding,
        error.SignatureMismatch,
        => error.CertificateSignatureInvalid,
        error.MessageTooLarge => error.CertificateInputTooLarge,
        else => failure,
    };
}

fn trusted_root(options: Options, workspace: *const Workspace) !u8 {
    const count = options.chain.spans.len;
    const last = workspace.certificates[count - 1];
    var failure: anyerror = error.CertificateUntrusted;
    for (options.roots.spans, 0..) |span, index| {
        const root = certificate.parse_anchor(options.roots.bytes[span.start..span.end]) catch |err|
            return signature_failure(err);
        const same = std.mem.eql(u8, last.raw, root.raw);
        if (!same and !std.mem.eql(u8, last.issuer, root.subject)) continue;
        const below = ca_below(workspace, if (same) count - 1 else count);
        validate_anchor(root, options, below) catch |err| {
            failure = err;
            continue;
        };
        if (!same) signed_by(last, root) catch |err| {
            failure = err;
            continue;
        };
        return @intCast(index);
    }
    return failure;
}

fn validate_anchor(parsed: certificate.Anchor, options: Options, below: u32) !void {
    try validate_public_key(parsed.public_key);
    try valid_time(parsed, options.now_sec);
    if (options.server_purpose_required) try server_purpose(parsed);
    try authority(parsed, below);
}

const factory = @import("testing/certificates.zig");
const test_now_sec = 1800000000;
const test_host = "tracker.example";

const TestChain = struct {
    bytes: [2 * factory.bytes_max]u8 = undefined,
    roots: [factory.bytes_max]u8 = undefined,
    spans: [2]Span = undefined,
    root_span: [1]Span = undefined,

    fn init(self: *TestChain, intermediate: factory.Options, root_limit: ?u32) !void {
        const root = try factory.create(.{
            .subject = "root",
            .issuer = "root",
            .subject_seed = @splat(1),
            .issuer_seed = @splat(1),
            .is_ca = true,
            .path_len = root_limit,
            .key_usage = 32,
        }, &self.roots);
        self.root_span[0] = .{ .start = 0, .end = @intCast(root.len) };
        const leaf = try factory.create(.{
            .subject = "leaf",
            .issuer = "intermediate",
            .subject_seed = @splat(3),
            .issuer_seed = @splat(2),
            .key_usage = 1,
            .server_auth = true,
            .dns_name = test_host,
        }, self.bytes[0..factory.bytes_max]);
        const issuer = try factory.create(intermediate, self.bytes[factory.bytes_max..]);
        self.spans = .{
            .{ .start = 0, .end = @intCast(leaf.len) },
            .{ .start = factory.bytes_max, .end = @intCast(factory.bytes_max + issuer.len) },
        };
    }

    fn options(self: *const TestChain) Options {
        return .{
            .chain = .{ .bytes = &self.bytes, .spans = &self.spans },
            .roots = .{ .bytes = &self.roots, .spans = &self.root_span },
            .hostname = test_host,
            .now_sec = test_now_sec,
        };
    }
};

fn intermediate_options() factory.Options {
    return .{
        .subject = "intermediate",
        .issuer = "root",
        .subject_seed = @splat(2),
        .issuer_seed = @splat(1),
        .is_ca = true,
        .path_len = 0,
        .key_usage = 32,
    };
}

fn change_self_signature_algorithm(source: []u8) !void {
    const algorithm = "\x30\x05\x06\x03\x2b\x65\x70";
    const first = std.mem.indexOf(u8, source, algorithm) orelse return error.TestUnexpectedResult;
    const last = std.mem.lastIndexOf(u8, source, algorithm) orelse return error.TestUnexpectedResult;
    if (first == last) return error.TestUnexpectedResult;
    source[first + algorithm.len - 1] = 0x71;
    source[last + algorithm.len - 1] = 0x71;
}

test "certificate anchors: configured wrapper never grants unknown peer signature authority" {
    var fixture: TestChain = undefined;
    try fixture.init(intermediate_options(), 1);
    const root = fixture.roots[0..fixture.root_span[0].end];
    try change_self_signature_algorithm(root);
    try std.testing.expectError(error.UnsupportedCertificateAlgorithm, certificate.parse(root));
    var workspace: Workspace = undefined;
    try std.testing.expectEqual(@as(u8, 0), (try verify(fixture.options(), &workspace)).anchor_index);
    fixture.bytes[fixture.spans[0].end - 1] ^= 1;
    try std.testing.expectError(error.CertificateSignatureInvalid, verify(fixture.options(), &workspace));
    fixture.bytes[fixture.spans[0].end - 1] ^= 1;
    const issuer = fixture.bytes[fixture.spans[1].start..fixture.spans[1].end];
    try change_self_signature_algorithm(issuer);
    try std.testing.expectError(error.UnsupportedCertificateAlgorithm, verify(fixture.options(), &workspace));
}

test "certificate chain: real ordered signatures reach only an explicit authorized root" {
    var fixture: TestChain = undefined;
    try fixture.init(intermediate_options(), 1);
    var workspace: Workspace = undefined;
    const result = try verify(fixture.options(), &workspace);
    try std.testing.expectEqual(@as(u8, 2), result.chain_len);
    try std.testing.expectEqual(@as(u8, 0), result.anchor_index);
    var altered = fixture.options();
    altered.hostname = "other.example";
    try std.testing.expectError(error.CertificateHostMismatch, verify(altered, &workspace));
    altered = fixture.options();
    altered.now_sec = 0;
    try std.testing.expectError(error.CertificateNotYetValid, verify(altered, &workspace));
    altered.now_sec = 2000000000;
    try std.testing.expectError(error.CertificateExpired, verify(altered, &workspace));
    const last_byte = fixture.spans[0].end - 1;
    fixture.bytes[last_byte] ^= 1;
    try std.testing.expectError(
        error.CertificateSignatureInvalid,
        verify(fixture.options(), &workspace),
    );
}

test "certificate chain: zero serial trusted authority still requires authenticated leaf" {
    var fixture: TestChain = undefined;
    try fixture.init(intermediate_options(), 1);
    const prefix = "\xa0\x03\x02\x01\x02\x02\x01\x01";
    const root = fixture.roots[0..fixture.root_span[0].end];
    const index = std.mem.indexOf(u8, root, prefix) orelse return error.TestUnexpectedResult;
    fixture.roots[index + prefix.len - 1] = 0;
    var workspace: Workspace = undefined;
    const verified = try verify(fixture.options(), &workspace);
    try std.testing.expectEqual(@as(u8, 0), verified.anchor_index);
    fixture.bytes[fixture.spans[0].end - 1] ^= 1;
    try std.testing.expectError(
        error.CertificateSignatureInvalid,
        verify(fixture.options(), &workspace),
    );
}

test "certificate chain: valid signatures do not authorize a non CA intermediate" {
    var fixture: TestChain = undefined;
    var options = intermediate_options();
    options.is_ca = false;
    options.key_usage = 1;
    options.path_len = null;
    try fixture.init(options, 1);
    const leaf_der = fixture.bytes[fixture.spans[0].start..fixture.spans[0].end];
    const issuer_der = fixture.bytes[fixture.spans[1].start..fixture.spans[1].end];
    const root_der = fixture.roots[0..fixture.root_span[0].end];
    try std.crypto.Certificate.verify(
        .{ .buffer = leaf_der, .index = 0 },
        .{ .buffer = issuer_der, .index = 0 },
        test_now_sec,
    );
    try std.crypto.Certificate.verify(
        .{ .buffer = issuer_der, .index = 0 },
        .{ .buffer = root_der, .index = 0 },
        test_now_sec,
    );
    var workspace: Workspace = undefined;
    try std.testing.expectError(
        error.CertificateAuthorityRequired,
        verify(fixture.options(), &workspace),
    );
}

test "certificate chain: CA key usage purpose and path limits are enforced" {
    const cases = [_]struct { options: factory.Options, root_limit: u32, failure: anyerror }{
        .{
            .options = intermediate_options(),
            .root_limit = 0,
            .failure = error.CertificatePathTooLong,
        },
        .{ .options = alter: {
            var value = intermediate_options();
            value.key_usage = 1;
            break :alter value;
        }, .root_limit = 1, .failure = error.CertificateKeyUsageInvalid },
        .{ .options = alter: {
            var value = intermediate_options();
            value.server_auth = false;
            break :alter value;
        }, .root_limit = 1, .failure = error.CertificatePurposeInvalid },
        .{ .options = alter: {
            var value = intermediate_options();
            value.include_basic_constraints = false;
            break :alter value;
        }, .root_limit = 1, .failure = error.CertificateAuthorityRequired },
    };
    var fixture: TestChain = undefined;
    var workspace: Workspace = undefined;
    for (cases) |case| {
        try fixture.init(case.options, case.root_limit);
        try std.testing.expectError(case.failure, verify(fixture.options(), &workspace));
    }
}

test "certificate chain: malformed bounds empty trust and repeated certificates reject" {
    var fixture: TestChain = undefined;
    try fixture.init(intermediate_options(), 1);
    var options = fixture.options();
    var workspace: Workspace = undefined;
    options.roots.spans = &.{};
    try std.testing.expectError(error.CertificateChainEmpty, verify(options, &workspace));
    options = fixture.options();
    options.chain.spans = &.{.{ .start = 0, .end = fixture.bytes.len + 1 }};
    try std.testing.expectError(error.InvalidCertificateSpan, verify(options, &workspace));
    options.chain.spans = &.{ fixture.spans[0], fixture.spans[0] };
    try std.testing.expectError(error.CertificateChainLoop, verify(options, &workspace));
    const many: [chain_max + 1]Span = @splat(fixture.spans[0]);
    options.chain.spans = &many;
    try std.testing.expectError(error.TooManyCertificates, verify(options, &workspace));
}

test "certificate chain: a trusted leaf cannot masquerade as a root authority" {
    var fixture: TestChain = undefined;
    try fixture.init(intermediate_options(), 1);
    var options = fixture.options();
    options.chain.spans = fixture.spans[0..1];
    options.roots = .{ .bytes = &fixture.bytes, .spans = fixture.spans[0..1] };
    var workspace: Workspace = undefined;
    try std.testing.expectError(error.CertificateAuthorityRequired, verify(options, &workspace));
}

test "certificate chain: bounded hostile chain inputs never create untrusted success" {
    try std.testing.fuzz({}, fuzz_chain, .{});
}

fn fuzz_chain(_: void, smith: *std.testing.Smith) !void {
    var bytes: [512]u8 = undefined;
    for (&bytes) |*byte| byte.* = smith.value(u8);
    const length = smith.index(bytes.len + 1);
    const span: Span = .{ .start = 0, .end = @intCast(length) };
    var workspace: Workspace = undefined;
    const options: Options = .{
        .chain = .{ .bytes = bytes[0..length], .spans = &.{span} },
        .roots = .{ .bytes = bytes[0..length], .spans = &.{span} },
        .hostname = test_host,
        .now_sec = test_now_sec,
    };
    if (verify(options, &workspace)) |_| return error.TestUnexpectedResult else |_| {}
}

test "certificate chain: weak and noncanonical public keys cannot become trusted identities" {
    const zero: [32]u8 = @splat(0);
    const noncanonical: [32]u8 = @splat(255);
    var neutral: [32]u8 = @splat(0);
    neutral[0] = 1;
    for ([_]signature.Key{
        .{ .ed25519 = &zero },
        .{ .ed25519 = &noncanonical },
        .{ .ed25519 = &neutral },
    }) |key| {
        try std.testing.expectError(error.CertificatePublicKeyInvalid, validate_public_key(key));
    }
    const pair = try Ed25519.KeyPair.generateDeterministic(@splat(7));
    try validate_public_key(.{ .ed25519 = &pair.public_key.bytes });
}

test "certificate chain: configured terminal anchor stays outside peer path and retains limits" {
    var fixture: TestChain = undefined;
    try fixture.init(intermediate_options(), 1);
    var bytes: [3 * factory.bytes_max]u8 = undefined;
    @memcpy(bytes[0..fixture.bytes.len], &fixture.bytes);
    const root_len = fixture.root_span[0].end;
    @memcpy(bytes[fixture.bytes.len..][0..root_len], fixture.roots[0..root_len]);
    const root_span: Span = .{
        .start = fixture.bytes.len,
        .end = @intCast(fixture.bytes.len + root_len),
    };
    const spans = [_]Span{ fixture.spans[0], fixture.spans[1], root_span };
    var options = fixture.options();
    options.chain = .{ .bytes = &bytes, .spans = &spans };
    var workspace: Workspace = undefined;
    const result = try verify(options, &workspace);
    try std.testing.expectEqual(@as(u8, 2), result.chain_len);
    try change_self_signature_algorithm(fixture.roots[0..root_len]);
    try change_self_signature_algorithm(bytes[root_span.start..root_span.end]);
    try std.testing.expectEqual(@as(u8, 2), (try verify(options, &workspace)).chain_len);
    bytes[root_span.end - 1] ^= 1;
    try std.testing.expectError(error.UnsupportedCertificateAlgorithm, verify(options, &workspace));
}

test "certificate chain: a server key cannot also claim certificate signing authority" {
    var fixture: TestChain = undefined;
    try fixture.init(intermediate_options(), 1);
    const leaf = try factory.create(.{
        .subject = "leaf",
        .issuer = "intermediate",
        .subject_seed = @splat(3),
        .issuer_seed = @splat(2),
        .key_usage = 33,
        .server_auth = true,
        .dns_name = test_host,
    }, fixture.bytes[0..factory.bytes_max]);
    fixture.spans[0].end = @intCast(leaf.len);
    var workspace: Workspace = undefined;
    try std.testing.expectError(
        error.CertificateKeyUsageInvalid,
        verify(fixture.options(), &workspace),
    );
}

test "certificate chain: verified keys borrow immutable caller DER beyond workspace reuse" {
    var fixture: TestChain = undefined;
    try fixture.init(intermediate_options(), 1);
    var workspace: Workspace = undefined;
    const result = try verify(fixture.options(), &workspace);
    try std.testing.expect(result.public_key == .ed25519);
    const bytes = result.public_key.ed25519;
    const first = @intFromPtr(&fixture.bytes) + fixture.spans[0].start;
    const last = @intFromPtr(&fixture.bytes) + fixture.spans[0].end;
    try std.testing.expect(@intFromPtr(bytes.ptr) >= first);
    try std.testing.expect(@intFromPtr(bytes.ptr) + bytes.len <= last);
    @memset(std.mem.asBytes(&workspace), 0xaa);
    const leaf = try Ed25519.KeyPair.generateDeterministic(@splat(3));
    try std.testing.expectEqualSlices(u8, &leaf.public_key.bytes, bytes);
}

test "certificate chain: unsupported issuer algorithms remain distinct from invalid signatures" {
    var fixture: TestChain = undefined;
    try fixture.init(intermediate_options(), 1);
    var subject = try certificate.parse(fixture.bytes[0..fixture.spans[0].end]);
    const span = fixture.spans[1];
    const issuer = try certificate.parse(fixture.bytes[span.start..span.end]);
    try signed_by(subject, issuer);
    subject.signature_algorithm = .ecdsa_sha256;
    try std.testing.expectError(error.UnsupportedCertificateAlgorithm, signed_by(subject, issuer));
    subject.signature_algorithm = .rsa_pkcs1_sha384;
    try std.testing.expectError(error.UnsupportedCertificateAlgorithm, signed_by(subject, issuer));
    subject.signature_algorithm = .ed25519;
    subject.signature = "short";
    try std.testing.expectError(error.CertificateSignatureInvalid, signed_by(subject, issuer));
    var point: [65]u8 = @splat(0);
    point[0] = 4;
    const invalid_point = validate_public_key(.{ .ecdsa_p256 = &point });
    try std.testing.expectError(error.CertificatePublicKeyInvalid, invalid_point);
    const modulus = @embedFile("testing/signature_vectors/rsa2048.modulus");
    try std.testing.expectError(error.CertificatePublicKeyInvalid, validate_public_key(.{
        .rsa = .{ .modulus = modulus, .exponent = &.{ 0, 3 } },
    }));
    try std.testing.expectError(error.UnsupportedCertificateAlgorithm, validate_public_key(.{
        .rsa = .{ .modulus = modulus[0..128], .exponent = &.{3} },
    }));
}

test "certificate chain: root search rejects inconsistent configured signature identifiers" {
    var fixture: TestChain = undefined;
    try fixture.init(intermediate_options(), 1);
    var roots: [2 * factory.bytes_max]u8 = undefined;
    const unrelated = try factory.create(.{
        .subject = "unrelated",
        .issuer = "unrelated",
        .subject_seed = @splat(8),
        .issuer_seed = @splat(8),
        .is_ca = true,
        .key_usage = 32,
        .not_before = "200101000000Z",
        .not_after = "210101000000Z",
    }, roots[0..factory.bytes_max]);
    const trusted_length = fixture.root_span[0].end;
    @memcpy(roots[factory.bytes_max..][0..trusted_length], fixture.roots[0..trusted_length]);
    const trusted: Span = .{
        .start = factory.bytes_max,
        .end = factory.bytes_max + trusted_length,
    };
    const unrelated_span: Span = .{ .start = 0, .end = @intCast(unrelated.len) };
    const spans = [_]Span{ unrelated_span, trusted };
    var options = fixture.options();
    options.roots = .{ .bytes = &roots, .spans = &spans };
    var workspace: Workspace = undefined;
    try std.testing.expectEqual(@as(u8, 1), (try verify(options, &workspace)).anchor_index);
    const oid = std.mem.indexOf(u8, unrelated, "\x06\x03\x2b\x65\x70") orelse
        return error.TestUnexpectedResult;
    roots[oid + 4] = 0x71;
    try std.testing.expectError(error.CertificateAlgorithmMismatch, verify(options, &workspace));
    roots[oid + 4] = 0x70;
    try change_self_signature_algorithm(roots[0..unrelated.len]);
    try std.testing.expectEqual(@as(u8, 1), (try verify(options, &workspace)).anchor_index);
    const reversed = [_]Span{ trusted, unrelated_span };
    options.roots.spans = &reversed;
    try std.testing.expectEqual(@as(u8, 0), (try verify(options, &workspace)).anchor_index);
}

test "certificate chain: exactly sixty four roots are bounded and return the final anchor" {
    var fixture: TestChain = undefined;
    try fixture.init(intermediate_options(), 1);
    var roots: [2 * factory.bytes_max]u8 = undefined;
    const unrelated = try factory.create(.{
        .subject = "unrelated",
        .issuer = "unrelated",
        .subject_seed = @splat(8),
        .issuer_seed = @splat(8),
        .is_ca = true,
        .key_usage = 32,
    }, roots[0..factory.bytes_max]);
    const length = fixture.root_span[0].end;
    @memcpy(roots[factory.bytes_max..][0..length], fixture.roots[0..length]);
    const trusted: Span = .{ .start = factory.bytes_max, .end = factory.bytes_max + length };
    var spans: [roots_max]Span = @splat(.{ .start = 0, .end = @intCast(unrelated.len) });
    spans[roots_max - 1] = trusted;
    var options = fixture.options();
    options.roots = .{ .bytes = &roots, .spans = &spans };
    var workspace: Workspace = undefined;
    const verified = try verify(options, &workspace);
    try std.testing.expectEqual(@as(u8, roots_max - 1), verified.anchor_index);
    const excessive: [roots_max + 1]Span = @splat(trusted);
    options.roots.spans = &excessive;
    try std.testing.expectError(error.TooManyCertificates, verify(options, &workspace));
    const bytes = try std.testing.allocator.alloc(u8, roots_max * certificate_bytes_max + 1);
    defer std.testing.allocator.free(bytes);
    options.roots = .{ .bytes = bytes, .spans = &spans };
    try std.testing.expectError(error.CertificateInputTooLarge, verify(options, &workspace));
}

test "certificate chain: parser key failures retain the certificate error contract" {
    var fixture: TestChain = undefined;
    try fixture.init(intermediate_options(), 1);
    const parsed = try certificate.parse(fixture.bytes[0..fixture.spans[0].end]);
    const offset = @intFromPtr(parsed.public_key.ed25519.ptr) - @intFromPtr(&fixture.bytes);
    @memset(fixture.bytes[offset..][0..32], 0);
    var workspace: Workspace = undefined;
    const options = fixture.options();
    try std.testing.expectError(error.CertificatePublicKeyInvalid, verify(options, &workspace));
}

const Profile = struct {
    leaf: []const u8,
    issuer: []const u8,
    root: []const u8,
    bad_signature: []const u8,
    wrong_host: []const u8,
    key_kind: std.meta.Tag(signature.Key),
    key_bytes: usize,
};

fn profile(comptime name: []const u8, kind: std.meta.Tag(signature.Key), bytes: usize) Profile {
    const prefix = "testing/tls_profiles/" ++ name ++ "/";
    return .{
        .leaf = @embedFile(prefix ++ "leaf.der"),
        .issuer = @embedFile(prefix ++ "issuer.der"),
        .root = @embedFile(prefix ++ "root.der"),
        .bad_signature = @embedFile(prefix ++ "leaf_bad_signature.der"),
        .wrong_host = @embedFile(prefix ++ "leaf_wrong_host.der"),
        .key_kind = kind,
        .key_bytes = bytes,
    };
}

const profiles = [_]Profile{
    profile("p256", .ecdsa_p256, 65),
    profile("p384", .ecdsa_p384, 97),
    profile("rsa2048", .rsa, 256),
    profile("rsa3072", .rsa, 384),
    profile("rsa4096", .rsa, 512),
    profile("p256_sha384", .ecdsa_p256, 65),
    profile("p384_sha256", .ecdsa_p384, 97),
    profile("ec_rsa", .rsa, 256),
    profile("rsa_ec", .ecdsa_p256, 65),
    profile("ed_ec", .ecdsa_p384, 97),
    profile("ed_rsa", .rsa, 512),
    profile("rsa_ec_ed", .ed25519, 32),
};

const ProfileChain = struct {
    bytes: [3 * certificate_bytes_max]u8 = undefined,
    spans: [3]Span = undefined,
    anchor: [1]Span = undefined,

    fn options(self: *ProfileChain, row: Profile, leaf: []const u8, include_root: bool) !Options {
        const certificates = [_][]const u8{ leaf, row.issuer, row.root };
        const count: usize = if (include_root) 3 else 2;
        var offset: u32 = 0;
        for (certificates[0..count], 0..) |bytes, index| {
            if (bytes.len > certificate_bytes_max) return error.TestUnexpectedResult;
            const end = offset + @as(u32, @intCast(bytes.len));
            @memcpy(self.bytes[offset..end], bytes);
            self.spans[index] = .{ .start = offset, .end = end };
            offset = end;
        }
        self.anchor[0] = .{ .start = 0, .end = @intCast(row.root.len) };
        return .{
            .chain = .{ .bytes = self.bytes[0..offset], .spans = self.spans[0..count] },
            .roots = .{ .bytes = row.root, .spans = &self.anchor },
            .hostname = "localhost",
            .now_sec = test_now_sec,
        };
    }
};

fn borrowed_key(bytes: []const u8, leaf: []const u8) !void {
    const begin = @intFromPtr(leaf.ptr);
    const end = begin + leaf.len;
    try std.testing.expect(@intFromPtr(bytes.ptr) >= begin);
    try std.testing.expect(@intFromPtr(bytes.ptr) + bytes.len <= end);
}

fn test_profile(row: Profile) !void {
    var fixture: ProfileChain = .{};
    var workspace: Workspace = undefined;
    for ([_]bool{ false, true }) |include_root| {
        var options = try fixture.options(row, row.leaf, include_root);
        const result = try verify(options, &workspace);
        try std.testing.expectEqual(row.key_kind, std.meta.activeTag(result.public_key));
        try std.testing.expectEqual(@as(u8, 2), result.chain_len);
        try std.testing.expectEqual(@as(u8, 0), result.anchor_index);
        const leaf = fixture.bytes[0..fixture.spans[0].end];
        switch (result.public_key) {
            .rsa => |key| {
                try borrowed_key(key.modulus, leaf);
                try borrowed_key(key.exponent, leaf);
                try std.testing.expectEqual(row.key_bytes, key.modulus.len);
            },
            .ed25519, .ecdsa_p256, .ecdsa_p384 => |key| {
                try borrowed_key(key, leaf);
                try std.testing.expectEqual(row.key_bytes, key.len);
            },
        }
        options.hostname = "127.0.0.1";
        _ = try verify(options, &workspace);
    }
}

test "certificate chain: independent Ed EC RSA and cross hash keys borrow caller DER" {
    for (profiles) |row| try test_profile(row);
}

fn test_profile_failures(row: Profile) !void {
    var fixture: ProfileChain = .{};
    var workspace: Workspace = undefined;
    var options = try fixture.options(row, row.bad_signature, false);
    try std.testing.expectError(error.CertificateSignatureInvalid, verify(options, &workspace));
    options = try fixture.options(row, row.wrong_host, false);
    try std.testing.expectError(error.CertificateHostMismatch, verify(options, &workspace));
    options = try fixture.options(row, row.leaf, false);
    options.now_sec = 0;
    try std.testing.expectError(error.CertificateNotYetValid, verify(options, &workspace));
    options.now_sec = 2000000000;
    try std.testing.expectError(error.CertificateExpired, verify(options, &workspace));
    options = try fixture.options(row, row.leaf, false);
    fixture.bytes[fixture.spans[1].end - 1] ^= 1;
    try std.testing.expectError(error.CertificateSignatureInvalid, verify(options, &workspace));
    options = try fixture.options(row, row.leaf, false);
    options.chain.spans = &.{ fixture.spans[0], fixture.spans[0] };
    try std.testing.expectError(error.CertificateChainLoop, verify(options, &workspace));
    options = try fixture.options(row, row.leaf, false);
    options.roots.spans = &.{};
    try std.testing.expectError(error.CertificateChainEmpty, verify(options, &workspace));
}

test "certificate chain: mixed profiles reject corrupt signatures wrong hosts time and loops" {
    for (profiles) |row| try test_profile_failures(row);
}

const ProfileStack = struct {
    failure: ?anyerror = null,

    fn run(self: *ProfileStack) void {
        for (profiles) |row| {
            test_profile(row) catch |err| {
                self.failure = err;
                return;
            };
        }
    }
};

test "certificate chain: all mixed profiles verify within an actual 256 KiB worker stack" {
    var task: ProfileStack = .{};
    const thread = try std.Thread.spawn(.{ .stack_size = 256 * 1024 }, ProfileStack.run, .{&task});
    thread.join();
    if (task.failure) |failure| return failure;
}
