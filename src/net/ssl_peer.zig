const std = @import("std");
const builtin = @import("builtin");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const mutual = @import("../tls/mutual.zig");
const mutual_wire = @import("../tls/mutual_wire.zig");
const peer_identity = @import("../tls/peer_identity.zig");
const chain = @import("../crypto/chain.zig");

pub const ssl_listen_port_default: u16 = 4433;
pub const info_hash_bytes = 20;
pub const server_name_bytes = 2 * info_hash_bytes;

pub const Torrent = struct {
    info_hash: [info_hash_bytes]u8,
    name: []const u8,
    roots: chain.Certificates,
    identity: *const peer_identity.Identity,
    alias: ?[info_hash_bytes]u8 = null,
    active: bool = true,

    pub fn matches(self: *const Torrent, info_hash: [info_hash_bytes]u8) bool {
        if (std.mem.eql(u8, &self.info_hash, &info_hash)) return true;
        const alias = self.alias orelse return false;
        return std.mem.eql(u8, &alias, &info_hash);
    }
};

pub fn server_name(info_hash: [info_hash_bytes]u8) [server_name_bytes]u8 {
    return std.fmt.bytesToHex(info_hash, .lower);
}

pub fn parse_server_name(name: []const u8) ![info_hash_bytes]u8 {
    if (name.len < server_name_bytes) return error.SslTorrentServerNameInvalid;
    var result: [info_hash_bytes]u8 = undefined;
    _ = std.fmt.hexToBytes(&result, name[0..server_name_bytes]) catch
        return error.SslTorrentServerNameInvalid;
    return result;
}

pub const Router = struct {
    torrents: []Torrent,
    len: u32 = 0,

    pub fn init(storage: []Torrent) Router {
        std.debug.assert(storage.len <= std.math.maxInt(u32));
        return .{ .torrents = storage };
    }

    pub fn add(self: *Router, torrent: Torrent) !u32 {
        if (torrent.name.len == 0) return error.SslTorrentNameEmpty;
        if (torrent.roots.spans.len == 0) return error.TlsTrustRequired;
        if (self.find(torrent.info_hash) != null) return error.SslTorrentDuplicate;
        if (torrent.alias) |alias| {
            if (self.find(alias) != null) return error.SslTorrentDuplicate;
        }
        for (self.torrents[0..self.len], 0..) |*slot, index| {
            if (slot.active) continue;
            slot.* = torrent;
            slot.active = true;
            return @intCast(index);
        }
        if (self.len == self.torrents.len) return error.SslTorrentTableFull;
        self.torrents[self.len] = torrent;
        self.torrents[self.len].active = true;
        self.len += 1;
        return self.len - 1;
    }

    pub fn remove(self: *Router, info_hash: [info_hash_bytes]u8) bool {
        const index = self.find(info_hash) orelse return false;
        self.torrents[index].active = false;
        return true;
    }

    pub fn find(self: *const Router, info_hash: [info_hash_bytes]u8) ?u32 {
        for (self.torrents[0..self.len], 0..) |slot, index| {
            if (slot.active and slot.matches(info_hash)) return @intCast(index);
        }
        return null;
    }

    pub fn selector(self: *const Router) mutual.Selector {
        return .{ .context = self, .select = select };
    }

    fn select(context: *const anyopaque, name: ?[]const u8) anyerror!mutual.ServerContext {
        const self: *const Router = @ptrCast(@alignCast(context));
        const requested = name orelse return error.SslTorrentServerNameMissing;
        const index = self.find(try parse_server_name(requested)) orelse
            return error.SslTorrentUnknown;
        const torrent = &self.torrents[index];
        return .{
            .slot = index,
            .trust = .{ .roots = torrent.roots, .expected_name = torrent.name },
            .identity = torrent.identity,
        };
    }
};

pub const ConnectOptions = struct {
    torrent: *const Torrent,
    timeout: Io.Timeout,
    now_sec: ?u64 = null,
    server_hash: ?[info_hash_bytes]u8 = null,
    key_share_group: mutual_wire.Group = .x25519,
};

pub fn connect(
    io: Io,
    stream: Io.net.Stream,
    options: ConnectOptions,
    workspace: *mutual.Workspace,
) !mutual.Connection {
    const hash = options.server_hash orelse options.torrent.info_hash;
    if (!options.torrent.matches(hash)) return error.SslTorrentUnknown;
    const name = server_name(hash);
    return mutual.Connection.client(io, stream, .{
        .server_name = &name,
        .trust = .{ .roots = options.torrent.roots, .expected_name = options.torrent.name },
        .identity = options.torrent.identity,
        .timeout = options.timeout,
        .now_sec = options.now_sec,
        .key_share_group = options.key_share_group,
    }, workspace);
}

pub const AcceptOptions = struct {
    router: *const Router,
    timeout: Io.Timeout,
    now_sec: ?u64 = null,
    groups: []const mutual_wire.Group = &mutual_wire.groups_default,
};

pub fn accept(
    io: Io,
    stream: Io.net.Stream,
    options: AcceptOptions,
    workspace: *mutual.Workspace,
) !mutual.Connection {
    return mutual.Connection.server(io, stream, .{
        .selector = options.router.selector(),
        .timeout = options.timeout,
        .now_sec = options.now_sec,
        .groups = options.groups,
    }, workspace);
}

const factory = @import("../crypto/testing/certificates.zig");
const tcp_listener = @import("tcp_listener.zig");
const tcp = @import("tcp_deadline.zig");
const handshake = @import("../peer/handshake.zig");
const Ed25519 = std.crypto.sign.Ed25519;
const test_now_sec = 1800000000;
const test_name = "ubuntu.iso";
const test_info_hash: [info_hash_bytes]u8 = @splat(0xab);

const Fixture = struct {
    root: [factory.bytes_max]u8 = undefined,
    root_len: usize = 0,
    root_span: [1]chain.Span = undefined,
    seeder: peer_identity.Identity = undefined,
    leecher: peer_identity.Identity = undefined,

    fn init(self: *Fixture) !void {
        const root = try factory.create(.{
            .subject = "torrent root",
            .issuer = "torrent root",
            .subject_seed = @splat(1),
            .issuer_seed = @splat(1),
            .is_ca = true,
            .key_usage = 32,
        }, &self.root);
        self.root_len = root.len;
        self.root_span = .{.{ .start = 0, .end = @intCast(root.len) }};
        self.seeder = try identity(.{ .seed = 2, .name = test_name });
        self.leecher = try identity(.{ .seed = 3, .name = test_name });
    }

    fn init_rsa(self: *Fixture) !void {
        var spans: [1]chain.Span = undefined;
        const root = try pem.decode(.{
            .source = @embedFile(fixtures ++ "root_rsa.pem"),
            .output = &self.root,
            .spans = &spans,
        });
        self.root_len = root.bytes.len;
        self.root_span = .{.{ .start = 0, .end = @intCast(root.bytes.len) }};
        self.seeder = try pem_identity(
            @embedFile(fixtures ++ "leaf_rsa.pem"),
            @embedFile(fixtures ++ "leaf_rsa.pkcs1.key"),
        );
        self.leecher = try pem_identity(
            @embedFile(fixtures ++ "leaf_p256.pem"),
            @embedFile(fixtures ++ "leaf_p256.key"),
        );
    }

    fn roots(self: *const Fixture) chain.Certificates {
        return .{ .bytes = self.root[0..self.root_len], .spans = &self.root_span };
    }

    fn torrent(self: *const Fixture, local: *const peer_identity.Identity) Torrent {
        return .{
            .info_hash = test_info_hash,
            .name = test_name,
            .roots = self.roots(),
            .identity = local,
        };
    }
};

const fixtures = "../crypto/testing/ssl_fixtures/";
const pem = @import("../crypto/pem.zig");

fn pem_identity(certificate_pem: []const u8, key_pem: []const u8) !peer_identity.Identity {
    var bytes: [factory.bytes_max]u8 = undefined;
    var spans: [1]chain.Span = undefined;
    const leaf = try pem.decode(.{ .source = certificate_pem, .output = &bytes, .spans = &spans });
    const key = try peer_identity.parse_private_key_pem(key_pem);
    return peer_identity.Identity.init(key, &.{leaf.bytes});
}

const IdentityOptions = struct { seed: u8, name: []const u8, issuer_seed: u8 = 1 };

fn identity(options: IdentityOptions) !peer_identity.Identity {
    var bytes: [factory.bytes_max]u8 = undefined;
    const leaf = try factory.create(.{
        .subject = "peer",
        .issuer = "torrent root",
        .subject_seed = @splat(options.seed),
        .issuer_seed = @splat(options.issuer_seed),
        .key_usage = 1,
        .dns_name = options.name,
    }, &bytes);
    const pair = try Ed25519.KeyPair.generateDeterministic(@splat(options.seed));
    return peer_identity.Identity.init(.{ .ed25519 = pair }, &.{leaf});
}

fn test_timeout() Io.Timeout {
    return .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(5) } };
}

const ServerTask = struct {
    server: *Io.net.Server,
    router: *const Router,
    workspace: *mutual.Workspace,
    groups: []const mutual_wire.Group = &mutual_wire.groups_default,
    failure: ?anyerror = null,
    slot: ?u32 = null,
    received_peer_id: [20]u8 = undefined,

    fn run(self: *ServerTask) Io.Cancelable!void {
        self.serve() catch |err| {
            self.failure = err;
        };
    }

    fn serve(self: *ServerTask) !void {
        const io = testing_io;
        const stream = try tcp.accept(io, self.server, test_timeout());
        var connection = try accept(io, stream, .{
            .router = self.router,
            .timeout = test_timeout(),
            .now_sec = test_now_sec,
            .groups = self.groups,
        }, self.workspace);
        defer connection.close();
        self.slot = connection.slot;
        var remote: [handshake.handshake_bytes_len]u8 = undefined;
        try connection.read_exact_plain(&remote);
        const decoded = try handshake.decode_handshake(&remote, .{ .info_hash = test_info_hash });
        self.received_peer_id = decoded.handshake.peer_id;
        var local: [handshake.handshake_bytes_len]u8 = undefined;
        try connection.write(try handshake.encode_handshake(.{
            .info_hash = test_info_hash,
            .peer_id = "-ZT0001-sslseeder000".*,
        }, &local));
        var payload: [40000]u8 = undefined;
        for (&payload, 0..) |*byte, index| byte.* = @truncate(index *% 13);
        try connection.write(&payload);
        try connection.shutdown();
    }
};

const Harness = struct {
    fixture: Fixture = .{},
    storage: [2]Torrent = undefined,
    router: Router = undefined,
    server: Io.net.Server = undefined,
    client_workspace: *mutual.Workspace = undefined,
    server_workspace: *mutual.Workspace = undefined,
    server_groups: []const mutual_wire.Group = &mutual_wire.groups_default,
    client_group: mutual_wire.Group = .x25519,
    server_hash: ?[info_hash_bytes]u8 = null,
    rsa: bool = false,

    fn init(self: *Harness) !void {
        if (self.rsa) try self.fixture.init_rsa() else try self.fixture.init();
        self.router = .init(&self.storage);
        _ = try self.router.add(self.fixture.torrent(&self.fixture.seeder));
        const allocator = std.testing.allocator;
        self.client_workspace = try allocator.create(mutual.Workspace);
        errdefer allocator.destroy(self.client_workspace);
        self.server_workspace = try allocator.create(mutual.Workspace);
        errdefer allocator.destroy(self.server_workspace);
        self.server = try tcp_listener.listen(testing_io, .{
            .address = .{ .ip4 = .loopback(0) },
        });
    }

    fn deinit(self: *Harness) void {
        self.server.deinit(testing_io);
        std.testing.allocator.destroy(self.client_workspace);
        std.testing.allocator.destroy(self.server_workspace);
    }

    fn run(self: *Harness, client_torrent: Torrent) !struct { ?anyerror, ?anyerror } {
        const io = testing_io;
        var task: ServerTask = .{
            .server = &self.server,
            .router = &self.router,
            .workspace = self.server_workspace,
            .groups = self.server_groups,
        };
        var future = try io.concurrent(ServerTask.run, .{&task});
        defer future.cancel(io) catch {};
        const client_result = self.client_session(client_torrent);
        try future.await(io);
        const client_failure: ?anyerror = if (client_result) |_| null else |err| err;
        return .{ client_failure, task.failure };
    }

    fn client_session(self: *Harness, client_torrent: Torrent) !void {
        const io = testing_io;
        const stream = try tcp.connect(io, self.server.socket.address, test_timeout());
        var connection = try connect(io, stream, .{
            .torrent = &client_torrent,
            .timeout = test_timeout(),
            .now_sec = test_now_sec,
            .server_hash = self.server_hash,
            .key_share_group = self.client_group,
        }, self.client_workspace);
        defer connection.close();
        var local: [handshake.handshake_bytes_len]u8 = undefined;
        try connection.write(try handshake.encode_handshake(.{
            .info_hash = test_info_hash,
            .peer_id = "-ZT0001-sslleecher00".*,
        }, &local));
        var remote: [handshake.handshake_bytes_len]u8 = undefined;
        try connection.read_exact_plain(&remote);
        const decoded = try handshake.decode_handshake(&remote, .{ .info_hash = test_info_hash });
        try std.testing.expectEqualStrings("-ZT0001-sslseeder000", &decoded.handshake.peer_id);
        var payload: [40000]u8 = undefined;
        try connection.read_exact_plain(&payload);
        for (payload, 0..) |byte, index| {
            try std.testing.expectEqual(@as(u8, @truncate(index *% 13)), byte);
        }
        var tail: [1]u8 = undefined;
        try std.testing.expectEqual(@as(usize, 0), try connection.read(&tail));
    }
};

test "SSL peer: mutual TLS handshake routes by SNI and carries peer wire data" {
    var harness: Harness = .{};
    try harness.init();
    defer harness.deinit();
    const failures = try harness.run(harness.fixture.torrent(&harness.fixture.leecher));
    if (failures[0]) |failure| return failure;
    if (failures[1]) |failure| return failure;
}

fn expect_success(harness: *Harness) !void {
    try harness.init();
    defer harness.deinit();
    const failures = try harness.run(harness.fixture.torrent(&harness.fixture.leecher));
    if (failures[0]) |failure| return failure;
    if (failures[1]) |failure| return failure;
}

test "SSL peer: HelloRetryRequest moves the key share to secp256r1" {
    var retry: Harness = .{ .server_groups = &.{.secp256r1} };
    try expect_success(&retry);
    var direct: Harness = .{ .client_group = .secp256r1 };
    try expect_success(&direct);
    var reverse: Harness = .{ .server_groups = &.{.x25519}, .client_group = .secp256r1 };
    try expect_success(&reverse);
}

test "SSL peer: RSA server and P-256 client certificates from an RSA root handshake" {
    var harness: Harness = .{ .rsa = true };
    try expect_success(&harness);
    var retried: Harness = .{ .rsa = true, .server_groups = &.{.secp256r1} };
    try expect_success(&retried);
}

test "SSL peer: v2 and hybrid torrents route by the truncated v2 alias" {
    const alias: [info_hash_bytes]u8 = @splat(0x5c);
    var harness: Harness = .{ .server_hash = alias };
    try harness.init();
    defer harness.deinit();
    harness.router.torrents[0].alias = alias;
    var client = harness.fixture.torrent(&harness.fixture.leecher);
    client.alias = alias;
    const failures = try harness.run(client);
    if (failures[0]) |failure| return failure;
    if (failures[1]) |failure| return failure;
    const full = std.fmt.bytesToHex(@as([32]u8, @splat(0x5c)), .lower);
    try std.testing.expectEqualSlices(u8, &alias, &try parse_server_name(&full));
    var other = client;
    other.alias = null;
    const io = testing_io;
    const stream = try tcp.connect(io, harness.server.socket.address, test_timeout());
    defer stream.close(io);
    const mismatch = connect(io, stream, .{
        .torrent = &other,
        .timeout = test_timeout(),
        .server_hash = alias,
    }, harness.client_workspace);
    try std.testing.expectError(error.SslTorrentUnknown, mismatch);
}

test "SSL peer: server rejects a client certificate from another root" {
    var harness: Harness = .{};
    try harness.init();
    defer harness.deinit();
    const stranger = try identity(.{ .seed = 4, .name = test_name, .issuer_seed = 9 });
    const failures = try harness.run(harness.fixture.torrent(&stranger));
    try std.testing.expect(failures[0] != null);
    try std.testing.expectEqual(@as(?anyerror, error.CertificateSignatureInvalid), failures[1]);
}

test "SSL peer: server requires a client certificate" {
    var harness: Harness = .{};
    try harness.init();
    defer harness.deinit();
    const io = testing_io;
    var task: ServerTask = .{
        .server = &harness.server,
        .router = &harness.router,
        .workspace = harness.server_workspace,
    };
    var future = try io.concurrent(ServerTask.run, .{&task});
    defer future.cancel(io) catch {};
    const stream = try tcp.connect(io, harness.server.socket.address, test_timeout());
    const name = server_name(test_info_hash);
    var connection = try mutual.Connection.client(io, stream, .{
        .server_name = &name,
        .trust = .{ .roots = harness.fixture.roots(), .expected_name = test_name },
        .identity = null,
        .timeout = test_timeout(),
        .now_sec = test_now_sec,
    }, harness.client_workspace);
    defer connection.close();
    var byte: [1]u8 = undefined;
    try expect_peer_alert(if (connection.read(&byte)) |_| null else |err| err);
    try future.await(io);
    try std.testing.expectEqual(@as(?anyerror, error.TlsCertificateRequired), task.failure);
}

fn expect_peer_alert(failure: ?anyerror) !void {
    const reset_discards_alert = builtin.os.tag == .windows and
        failure != null and failure.? == error.ConnectionResetByPeer;
    if (reset_discards_alert) return;
    try std.testing.expectEqual(@as(?anyerror, error.TlsPeerAlert), failure);
}

test "SSL peer: unknown SNI and torrent name mismatch reject" {
    var harness: Harness = .{};
    try harness.init();
    defer harness.deinit();
    var unknown = harness.fixture.torrent(&harness.fixture.leecher);
    unknown.info_hash = @splat(0xcd);
    const failures = try harness.run(unknown);
    try expect_peer_alert(failures[0]);
    try std.testing.expectEqual(@as(?anyerror, error.TlsUnknownServerName), failures[1]);
    const renamed = try identity(.{ .seed = 5, .name = "another.iso" });
    const mismatch = try harness.run(harness.fixture.torrent(&renamed));
    try std.testing.expect(mismatch[0] != null);
    try std.testing.expectEqual(
        @as(?anyerror, error.CertificateTorrentNameMismatch),
        mismatch[1],
    );
}

test "SSL peer: client rejects a server certificate for another torrent name" {
    var harness: Harness = .{};
    try harness.init();
    defer harness.deinit();
    const renamed = try identity(.{ .seed = 6, .name = "another.iso" });
    harness.router.torrents[0].identity = &renamed;
    const failures = try harness.run(harness.fixture.torrent(&harness.fixture.leecher));
    const expected: ?anyerror = error.CertificateTorrentNameMismatch;
    try std.testing.expectEqual(expected, failures[0]);
    try std.testing.expect(failures[1] != null);
}

test "SSL peer: router names slots and rejects duplicates bad names and full tables" {
    var fixture: Fixture = .{};
    try fixture.init();
    var storage: [1]Torrent = undefined;
    var router: Router = .init(&storage);
    const torrent = fixture.torrent(&fixture.seeder);
    try std.testing.expectEqual(@as(u32, 0), try router.add(torrent));
    try std.testing.expectError(error.SslTorrentDuplicate, router.add(torrent));
    var other = torrent;
    other.info_hash = @splat(1);
    try std.testing.expectError(error.SslTorrentTableFull, router.add(other));
    const name = server_name(test_info_hash);
    try std.testing.expectEqualStrings("abababababababababababababababababababab", &name);
    const upper = "ABABABABABABABABABABABABABABABABABABABAB";
    const selected = try router.selector().select(&router, upper);
    try std.testing.expectEqual(@as(u32, 0), selected.slot);
    try std.testing.expectError(error.SslTorrentServerNameMissing, Router.select(&router, null));
    try std.testing.expectError(error.SslTorrentServerNameInvalid, Router.select(&router, "ab"));
    const missing = server_name(@splat(1));
    try std.testing.expectError(error.SslTorrentUnknown, Router.select(&router, &missing));
    try std.testing.expect(router.remove(test_info_hash));
    try std.testing.expectEqual(@as(u32, 0), try router.add(other));
    var nameless = torrent;
    nameless.name = "";
    try std.testing.expectError(error.SslTorrentNameEmpty, router.add(nameless));
}
