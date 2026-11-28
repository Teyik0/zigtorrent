const std = @import("std");
const Io = std.Io;
const Sha1 = std.crypto.hash.Sha1;
const bencode = @import("../bencode.zig");
const metainfo = @import("metainfo.zig");
const signing = @import("signing.zig");
const certificate = @import("../crypto/certificate.zig");
const signature = @import("../crypto/signature.zig");

pub const url_bytes_max = 2048;
pub const torrent_bytes_max = 8 * 1024 * 1024;
pub const info_nodes_max = 64;
pub const poll_interval_ms_min: u64 = 60_000;
pub const poll_interval_ms_max: u64 = 7 * 24 * 3600 * 1000;
pub const poll_interval_ms_default: u64 = 3600 * 1000;

pub const Feed = struct {
    info_hash: [20]u8,
    update_url: ?[]const u8 = null,
    originator: ?[]const u8 = null,
};

pub fn parse(source: []const u8, nodes: []bencode.Node) !Feed {
    if (source.len > torrent_bytes_max) return error.InputTooLarge;
    const tree = try bencode.parse_with_buffer(source, nodes, .{
        .dict_keys_max = bencode.dict_keys_limit,
    });
    const root = tree.root() orelse return error.InvalidMetainfo;
    if (root.data != .dict) return error.InvalidMetainfo;
    const info_index = tree.get(tree.root_index, "info") orelse return error.MissingField;
    const info = tree.get_node(info_index) orelse return error.InvalidMetainfo;
    if (info.data != .dict) return error.InvalidMetainfo;
    const info_bytes = tree.bytes(info.raw) orelse return error.InvalidMetainfo;
    var result: Feed = .{ .info_hash = undefined };
    Sha1.hash(info_bytes, &result.info_hash, .{});
    result.update_url = try optional_url(tree, info_index);
    if (tree.get(info_index, "originator")) |index| {
        const originator = try string(tree, index);
        if (originator.len == 0 or originator.len > certificate.bytes_max) {
            return error.InvalidOriginator;
        }
        result.originator = originator;
    }
    return result;
}

fn optional_url(tree: bencode.Tree, dictionary: bencode.NodeIndex) !?[]const u8 {
    const index = tree.get(dictionary, "update-url") orelse return null;
    const url = string(tree, index) catch return error.InvalidUpdateUrl;
    try validate_url(url);
    return url;
}

fn string(tree: bencode.Tree, index: bencode.NodeIndex) ![]const u8 {
    const node = tree.get_node(index) orelse return error.InvalidFieldType;
    if (node.data != .string) return error.InvalidFieldType;
    return tree.bytes(node.data.string) orelse error.InvalidFieldType;
}

pub fn validate_url(url: []const u8) !void {
    if (url.len == 0 or url.len > url_bytes_max) return error.InvalidUpdateUrl;
    const authority = if (std.ascii.startsWithIgnoreCase(url, "http://"))
        url[7..]
    else if (std.ascii.startsWithIgnoreCase(url, "https://"))
        url[8..]
    else
        return error.InvalidUpdateUrl;
    if (authority.len == 0 or authority[0] == '/') return error.InvalidUpdateUrl;
    for (url) |byte| {
        if (byte <= ' ' or byte >= 127) return error.InvalidUpdateUrl;
    }
}

pub fn request_url(update_url: []const u8, info_hash: [20]u8, output: []u8) ![]const u8 {
    try validate_url(update_url);
    const fragment = std.mem.indexOfScalar(u8, update_url, '#') orelse update_url.len;
    const base = update_url[0..fragment];
    const separator: []const u8 = if (std.mem.indexOfScalar(u8, base, '?') == null)
        "?"
    else if (base[base.len - 1] == '?' or base[base.len - 1] == '&')
        ""
    else
        "&";
    var writer: Io.Writer = .fixed(output);
    writer.print("{s}{s}info_hash={x}", .{ base, separator, &info_hash }) catch
        return error.BufferTooSmall;
    return writer.buffered();
}

pub const Verification = struct {
    now_sec: u64,
    rsa_algorithm: signing.Algorithm = .rsa_pkcs1_sha1,
};

pub const Endorsement = struct {
    signer: []const u8,
    update_url: ?[]const u8,
};

pub fn originator_endorsement(
    signatures: signing.Signatures,
    originator_der: []const u8,
    verification: Verification,
) !?Endorsement {
    const originator = try certificate.parse_anchor(originator_der);
    const algorithm = try algorithm_for(originator.public_key, verification.rsa_algorithm);
    for (signatures.entries) |entry| {
        const trust = trust_for(signatures, entry, originator, .{
            .algorithm = algorithm,
            .anchor_der = originator_der,
            .now_sec = verification.now_sec,
        }) catch continue;
        const verified = signing.verify_entry(signatures, entry, trust) catch continue;
        return .{
            .signer = verified.signer,
            .update_url = try signature_update_url(signatures.bytes(entry.info)),
        };
    }
    return null;
}

fn trust_for(
    signatures: signing.Signatures,
    entry: signing.Entry,
    originator: certificate.Anchor,
    anchor: signing.AnchorTrust,
) !signing.Trust {
    if (signatures.bytes(entry.certificate).len != 0) return .{ .anchor = anchor };
    if (anchor.now_sec < originator.not_before_sec) return error.CertificateNotYetValid;
    if (anchor.now_sec > originator.not_after_sec) return error.CertificateExpired;
    return .{ .key = .{ .algorithm = anchor.algorithm, .key = originator.public_key } };
}

pub fn algorithm_for(key: signature.Key, rsa_algorithm: signing.Algorithm) !signing.Algorithm {
    return switch (key) {
        .ed25519 => .ed25519,
        .ecdsa_p256 => .ecdsa_p256_sha256,
        .ecdsa_p384 => .ecdsa_p384_sha384,
        .rsa => switch (rsa_algorithm) {
            .rsa_pkcs1_sha1, .rsa_pkcs1_sha256 => rsa_algorithm,
            else => error.AlgorithmKeyMismatch,
        },
    };
}

fn signature_update_url(info: []const u8) !?[]const u8 {
    if (info.len == 0) return null;
    var nodes: [info_nodes_max]bencode.Node = undefined;
    const tree = bencode.parse_with_buffer(info, &nodes, .{
        .dict_keys_max = bencode.dict_keys_limit,
    }) catch
        return error.InvalidSignatures;
    return optional_url(tree, tree.root_index);
}

pub const Response = struct {
    status: u16,
    body: []const u8,
};

pub const Current = struct {
    info_hash: [20]u8,
    originator: ?[]const u8,
};

pub const Buffers = struct {
    torrent: metainfo.Buffers,
    signature_nodes: []bencode.Node,
    signature_entries: []signing.Entry,
};

pub const Update = struct {
    info_hash: [20]u8,
    torrent: []const u8,
    automatic: bool,
    signer: ?[]const u8,
    next_update_url: ?[]const u8,
};

pub const Outcome = union(enum) {
    no_update,
    unchanged,
    update: Update,
};

pub fn evaluate(
    response: Response,
    current: Current,
    verification: Verification,
    buffers: Buffers,
) !Outcome {
    if (response.status != 200) return .no_update;
    if (response.body.len > torrent_bytes_max) return error.InputTooLarge;
    const torrent = metainfo.parse(response.body, buffers.torrent) catch
        return error.InvalidUpdateTorrent;
    if (std.mem.eql(u8, &torrent.info_hash, &current.info_hash)) return .unchanged;
    const feed = try parse(response.body, buffers.torrent.nodes);
    var result: Update = .{
        .info_hash = torrent.info_hash,
        .torrent = response.body,
        .automatic = false,
        .signer = null,
        .next_update_url = feed.update_url,
    };
    const originator = current.originator orelse return .{ .update = result };
    const signatures = try signing.parse(
        response.body,
        buffers.signature_nodes,
        buffers.signature_entries,
    );
    const endorsement = try originator_endorsement(signatures, originator, verification) orelse
        return .{ .update = result };
    result.automatic = true;
    result.signer = endorsement.signer;
    if (endorsement.update_url) |url| result.next_update_url = url;
    return .{ .update = result };
}

pub const Poll = struct {
    interval_ms: u64 = poll_interval_ms_default,
    next_ms: u64 = 0,
    retired: bool = false,

    pub fn init(interval_ms: u64, now_ms: u64) !Poll {
        if (interval_ms < poll_interval_ms_min or interval_ms > poll_interval_ms_max) {
            return error.InvalidPollInterval;
        }
        return .{ .interval_ms = interval_ms, .next_ms = now_ms };
    }

    pub fn due(self: *const Poll, now_ms: u64) bool {
        return !self.retired and now_ms >= self.next_ms;
    }

    pub fn record(self: *Poll, now_ms: u64, outcome: std.meta.Tag(Outcome)) void {
        std.debug.assert(!self.retired);
        if (outcome == .update) {
            self.retired = true;
            return;
        }
        self.next_ms = now_ms +| self.interval_ms;
    }
};

const Ed25519 = std.crypto.sign.Ed25519;
const factory = @import("../crypto/testing/certificates.zig");
const test_now_sec: u64 = 1800000000;

const TestTorrent = struct {
    originator: []const u8 = "",
    update_url: []const u8 = "",
    name: []const u8 = "a",
    signer_seed: ?u8 = null,
    signature_info: []const u8 = "",
};

fn test_info(output: []u8, options: TestTorrent) ![]const u8 {
    var writer: Io.Writer = .fixed(output);
    try writer.print("d6:lengthi3e4:name{d}:{s}", .{ options.name.len, options.name });
    if (options.originator.len != 0) {
        try writer.print("10:originator{d}:", .{options.originator.len});
        try writer.writeAll(options.originator);
    }
    try writer.writeAll("12:piece lengthi16384e6:pieces20:aaaaaaaaaaaaaaaaaaaa");
    if (options.update_url.len != 0) {
        try writer.print("10:update-url{d}:{s}", .{ options.update_url.len, options.update_url });
    }
    try writer.writeAll("e");
    return writer.buffered();
}

fn test_torrent(output: []u8, options: TestTorrent) ![]const u8 {
    var info_buffer: [factory.bytes_max + 512]u8 = undefined;
    const info = try test_info(&info_buffer, options);
    var writer: Io.Writer = .fixed(output);
    try writer.writeAll("d4:info");
    try writer.writeAll(info);
    if (options.signer_seed) |seed| {
        const pair = try Ed25519.KeyPair.generateDeterministic(@splat(seed));
        var message: [factory.bytes_max + 1024]u8 = undefined;
        @memcpy(message[0..info.len], info);
        const extra = options.signature_info;
        @memcpy(message[info.len..][0..extra.len], extra);
        const raw = (try pair.sign(message[0 .. info.len + extra.len], null)).toBytes();
        try writer.writeAll("10:signaturesd14:com.bittorrentd");
        if (options.signature_info.len != 0) {
            try writer.print("4:info{s}", .{options.signature_info});
        }
        try writer.writeAll("9:signature64:");
        try writer.writeAll(&raw);
        try writer.writeAll("ee");
    }
    try writer.writeAll("e");
    return writer.buffered();
}

fn test_originator(output: []u8, seed: u8) ![]const u8 {
    return factory.create(.{
        .subject = "com.bittorrent",
        .issuer = "com.bittorrent",
        .subject_seed = @splat(seed),
        .issuer_seed = @splat(seed),
        .is_ca = true,
        .key_usage = certificate.digital_signature | certificate.key_cert_sign,
    }, output);
}

test "BEP39 metainfo: update-url and originator are read from the info dictionary" {
    var der_buffer: [factory.bytes_max]u8 = undefined;
    const originator = try test_originator(&der_buffer, 9);
    var bytes: [8192]u8 = undefined;
    const source = try test_torrent(&bytes, .{
        .originator = originator,
        .update_url = "http://www.bittorrent.com/update-feed",
    });
    var nodes: [64]bencode.Node = undefined;
    const feed = try parse(source, &nodes);
    try std.testing.expectEqualStrings("http://www.bittorrent.com/update-feed", feed.update_url.?);
    try std.testing.expectEqualSlices(u8, originator, feed.originator.?);
    var info_buffer: [8192]u8 = undefined;
    const info = try test_info(&info_buffer, .{
        .originator = originator,
        .update_url = "http://www.bittorrent.com/update-feed",
    });
    var expected: [20]u8 = undefined;
    Sha1.hash(info, &expected, .{});
    try std.testing.expectEqualSlices(u8, &expected, &feed.info_hash);
    const plain = try parse(try test_torrent(&bytes, .{}), &nodes);
    try std.testing.expect(plain.update_url == null and plain.originator == null);
    const hostile = .{
        .{ "d4:infod10:update-urli1eee", error.InvalidUpdateUrl },
        .{ "d4:infod10:update-url9:ftp://a/bee", error.InvalidUpdateUrl },
        .{ "d4:infod10:originator0:ee", error.InvalidOriginator },
        .{ "d4:infoi1ee", error.InvalidMetainfo },
        .{ "de", error.MissingField },
    };
    inline for (hostile) |case| try std.testing.expectError(case[1], parse(case[0], &nodes));
}

test "BEP39 request: info_hash hex parameter is appended to the feed URL" {
    const info_hash: [20]u8 = @splat(0xab);
    const hex = "abababababababababababababababababababab";
    var output: [256]u8 = undefined;
    try std.testing.expectEqualStrings(
        "http://www.bittorrent.com/update-feed?info_hash=" ++ hex,
        try request_url("http://www.bittorrent.com/update-feed", info_hash, &output),
    );
    try std.testing.expectEqualStrings(
        "https://feed.test/u?k=v&info_hash=" ++ hex,
        try request_url("https://feed.test/u?k=v#frag", info_hash, &output),
    );
    try std.testing.expectEqualStrings(
        "https://feed.test/u?info_hash=" ++ hex,
        try request_url("https://feed.test/u?", info_hash, &output),
    );
    const invalid = [_][]const u8{ "", "udp://a/b", "http://", "http:///x", "http://a/ b" };
    for (invalid) |url| {
        try std.testing.expectError(error.InvalidUpdateUrl, request_url(url, info_hash, &output));
    }
    try std.testing.expectError(
        error.BufferTooSmall,
        request_url("http://a/b", info_hash, output[0..20]),
    );
}

const TestBuffers = struct {
    nodes: [128]bencode.Node = undefined,
    files: [4]metainfo.File = undefined,
    components: [8]bencode.Span = undefined,
    signature_nodes: [64]bencode.Node = undefined,
    entries: [4]signing.Entry = undefined,

    fn evaluate_body(
        self: *TestBuffers,
        status: u16,
        body: []const u8,
        current: Current,
        now_sec: u64,
    ) !Outcome {
        return evaluate(.{ .status = status, .body = body }, current, .{
            .now_sec = now_sec,
        }, self.buffers());
    }

    fn buffers(self: *TestBuffers) Buffers {
        return .{
            .torrent = .{
                .nodes = &self.nodes,
                .files = &self.files,
                .path_components = &self.components,
            },
            .signature_nodes = &self.signature_nodes,
            .signature_entries = &self.entries,
        };
    }
};

test "BEP39 response: originator signatures authorize automatic updates" {
    var der_buffer: [factory.bytes_max]u8 = undefined;
    const originator = try test_originator(&der_buffer, 9);
    var current_bytes: [8192]u8 = undefined;
    var nodes: [64]bencode.Node = undefined;
    const old = try parse(try test_torrent(&current_bytes, .{
        .originator = originator,
        .update_url = "http://feed.test/a",
    }), &nodes);
    const current: Current = .{ .info_hash = old.info_hash, .originator = old.originator };
    var test_buffers: TestBuffers = .{};
    var bytes: [8192]u8 = undefined;
    const next = try test_torrent(&bytes, .{
        .name = "b",
        .update_url = "http://feed.test/b",
        .signer_seed = 9,
        .signature_info = "d10:update-url18:http://feed.test/ce",
    });
    const outcome = try test_buffers.evaluate_body(200, next, current, test_now_sec);
    const update = outcome.update;
    try std.testing.expect(update.automatic);
    try std.testing.expectEqualStrings("com.bittorrent", update.signer.?);
    try std.testing.expectEqualStrings("http://feed.test/c", update.next_update_url.?);
    var forged_bytes: [8192]u8 = undefined;
    const forged = try test_torrent(&forged_bytes, .{
        .name = "b",
        .update_url = "http://feed.test/b",
        .signer_seed = 8,
    });
    const manual = (try test_buffers.evaluate_body(200, forged, current, test_now_sec)).update;
    try std.testing.expect(!manual.automatic);
    try std.testing.expectEqualStrings("http://feed.test/b", manual.next_update_url.?);
    const late = (try test_buffers.evaluate_body(200, next, current, 2000000000)).update;
    try std.testing.expect(!late.automatic);
}

test "BEP39 response: status unchanged torrents and invalid bodies are explicit" {
    var current_bytes: [8192]u8 = undefined;
    const body = try test_torrent(&current_bytes, .{ .update_url = "http://feed.test/a" });
    var nodes: [64]bencode.Node = undefined;
    const old = try parse(body, &nodes);
    const current: Current = .{ .info_hash = old.info_hash, .originator = null };
    var test_buffers: TestBuffers = .{};
    const missing = try test_buffers.evaluate_body(404, "", current, test_now_sec);
    try std.testing.expectEqual(Outcome.no_update, missing);
    const same = try test_buffers.evaluate_body(200, body, current, test_now_sec);
    try std.testing.expectEqual(Outcome.unchanged, same);
    try std.testing.expectError(
        error.InvalidUpdateTorrent,
        test_buffers.evaluate_body(200, "<html>", current, test_now_sec),
    );
    var bytes: [8192]u8 = undefined;
    const unsigned = try test_torrent(&bytes, .{ .name = "z" });
    const update = (try test_buffers.evaluate_body(200, unsigned, current, test_now_sec)).update;
    try std.testing.expect(!update.automatic and update.next_update_url == null);
}

test "BEP39 polling: feeds are checked periodically and retired after an update" {
    try std.testing.expectError(error.InvalidPollInterval, Poll.init(1000, 0));
    var poll = try Poll.init(poll_interval_ms_min, 500);
    try std.testing.expect(poll.due(500));
    poll.record(500, .no_update);
    try std.testing.expect(!poll.due(500 + poll_interval_ms_min - 1));
    try std.testing.expect(poll.due(500 + poll_interval_ms_min));
    poll.record(500 + poll_interval_ms_min, .update);
    try std.testing.expect(!poll.due(std.math.maxInt(u64)));
}
