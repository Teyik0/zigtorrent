const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const policy = @import("ip_filter_controller.zig");
const deadline = @import("tcp_deadline.zig");
const mse = @import("mse/root.zig");
const proxy = @import("proxy/root.zig");
const socket_options = @import("socket_options.zig");
const peer_handshake = @import("../peer/handshake.zig");
const tcp_module = @import("tcp.zig");
const utp_stream = @import("utp/stream.zig");
const failure_scope = @import("peer_failure.zig");

pub const pe_support_entries_max = 64;

pub const PeSupport = struct {
    mutex: Io.Mutex = .init,
    addresses: [pe_support_entries_max]Io.net.IpAddress = undefined,
    supported: [pe_support_entries_max]bool = undefined,
    length: u8 = 0,
    cursor: u8 = 0,

    pub fn lookup(self: *PeSupport, io: Io, address: Io.net.IpAddress) bool {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const index = self.find(address) orelse return true;
        return self.supported[index];
    }

    pub fn record(self: *PeSupport, io: Io, address: Io.net.IpAddress, supported: bool) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const index = self.find(address) orelse self.claim();
        self.addresses[index] = address;
        self.supported[index] = supported;
    }

    fn find(self: *const PeSupport, address: Io.net.IpAddress) ?u8 {
        for (self.addresses[0..self.length], 0..) |*known, index| {
            if (known.eql(&address)) return @intCast(index);
        }
        return null;
    }

    fn claim(self: *PeSupport) u8 {
        if (self.length < pe_support_entries_max) {
            self.length += 1;
            return self.length - 1;
        }
        const index = self.cursor;
        self.cursor = @intCast((@as(u32, self.cursor) + 1) % pe_support_entries_max);
        return index;
    }
};

pub const Encryption = struct {
    settings: mse.policy.Settings,
    info_hash: [20]u8,
    state: *mse.duplex.Duplex,
    pe_support: bool = true,
    pe_support_cache: ?*PeSupport = null,
};

pub const Options = struct {
    address: Io.net.IpAddress,
    timeout: Io.Timeout,
    peer_filter: ?*policy.Controller = null,
    encryption: ?Encryption = null,
    proxy: ?proxy.Config = null,
    socket: socket_options.Options = .{},
};

pub fn encryption_for(
    settings: mse.policy.Settings,
    info_hash: [20]u8,
    state: *mse.duplex.Duplex,
    cache: ?*PeSupport,
) ?Encryption {
    if (settings.out_policy == .disabled) return null;
    return .{
        .settings = settings,
        .info_hash = info_hash,
        .state = state,
        .pe_support_cache = cache,
    };
}

pub fn require_utp_route(proxy_config: ?proxy.Config) !void {
    if (!proxy.exposure(proxy_config).outgoing_utp) return error.SourceRouteDenied;
}

pub const UtpAttempt = struct {
    encryption: ?Encryption,
    address: Io.net.IpAddress,
    timeout: Io.Timeout,
};

pub const UtpOutcome = union(enum) {
    plaintext,
    encrypted: *mse.duplex.Duplex,
    retry_plaintext,
};

pub fn secure_utp(io: Io, stream: *utp_stream.Stream, attempt: UtpAttempt) !UtpOutcome {
    const encryption = attempt.encryption orelse return .plaintext;
    const supported = if (encryption.pe_support_cache) |cache|
        cache.lookup(io, attempt.address)
    else
        encryption.pe_support;
    const first = mse.policy.first_attempt(encryption.settings, supported);
    if (first == .plaintext_handshake) return .plaintext;
    mse.socket.initiate_utp(io, stream, .{
        .info_hash = encryption.info_hash,
        .level = encryption.settings.allowed_level,
        .timeout = attempt.timeout,
    }, encryption.state) catch |err| {
        encryption.state.clear();
        const failure = peer_failure(err);
        if (!negotiation_retryable(err)) return failure;
        const retry = mse.policy.retry_attempt(encryption.settings, .encrypted_handshake) orelse
            return failure;
        if (retry != .plaintext_handshake) return failure;
        if (encryption.pe_support_cache) |cache| cache.record(
            io,
            attempt.address,
            mse.policy.pe_support_after_failure(encryption.settings, .encrypted_handshake),
        );
        return .retry_plaintext;
    };
    return .{ .encrypted = encryption.state };
}

pub const UtpLink = struct {
    stream: utp_stream.Stream,
    encryption: ?*mse.duplex.Duplex = null,

    pub fn deinit(self: *UtpLink) void {
        if (self.encryption) |state| state.clear();
        self.stream.deinit();
    }
};

pub const UtpDial = struct {
    stream: utp_stream.Options,
    workspace: *utp_stream.Workspace,
    encryption: ?Encryption,
    timeout: Io.Timeout,
};

pub fn connect_secure_utp(io: Io, dial: UtpDial) !UtpLink {
    var link: UtpLink = .{
        .stream = try utp_stream.Stream.connect(io, dial.stream, dial.workspace),
    };
    const outcome = secure_utp(io, &link.stream, .{
        .encryption = dial.encryption,
        .address = dial.stream.address,
        .timeout = dial.timeout,
    }) catch |err| {
        link.stream.abandon();
        return err;
    };
    switch (outcome) {
        .plaintext => {},
        .encrypted => |state| link.encryption = state,
        .retry_plaintext => {
            link.stream.abandon();
            link.stream = try utp_stream.Stream.connect(io, dial.stream, dial.workspace);
        },
    }
    return link;
}

pub fn utp_handshake_failed(
    io: Io,
    encryption: ?Encryption,
    address: Io.net.IpAddress,
    attempt: mse.policy.Attempt,
) void {
    const value = encryption orelse return;
    const cache = value.pe_support_cache orelse return;
    cache.record(io, address, mse.policy.pe_support_after_failure(value.settings, attempt));
}

const PeSupportRecord = struct {
    cache: *PeSupport,
    settings: mse.policy.Settings,
    address: Io.net.IpAddress,
};

pub const Adoption = struct {
    address: Io.net.IpAddress,
    peer_filter: ?*policy.Controller = null,
};

pub const Connection = struct {
    stream: Io.net.Stream,
    filter_lease: ?policy.TcpLease = null,
    closed: bool = false,
    encryption: ?*mse.duplex.Duplex = null,
    attempt: mse.policy.Attempt = .plaintext_handshake,
    pe_support: ?PeSupportRecord = null,

    pub fn open(io: Io, options: Options) !Connection {
        var bounded = options;
        bounded.timeout = options.timeout.toDeadline(io);
        const encryption = bounded.encryption orelse return open_plaintext(io, bounded);
        const supported = if (encryption.pe_support_cache) |cache|
            cache.lookup(io, options.address)
        else
            encryption.pe_support;
        const first = mse.policy.first_attempt(encryption.settings, supported);
        var connection = if (first == .plaintext_handshake)
            try open_plaintext(io, bounded)
        else
            try open_encrypted(io, bounded, encryption);
        if (encryption.pe_support_cache) |cache| connection.pe_support = .{
            .cache = cache,
            .settings = encryption.settings,
            .address = options.address,
        };
        return connection;
    }

    fn open_plaintext(io: Io, options: Options) !Connection {
        if (options.peer_filter) |filter| try filter.require_peer(io, options.address);
        const stream = try proxy.route.connect(io, .{
            .config = options.proxy,
            .use = .peer_tcp,
            .address = options.address,
            .timeout = options.timeout,
        });
        _ = socket_options.apply_stream(stream, options.address, options.socket);
        return adopt(io, stream, .{
            .address = options.address,
            .peer_filter = options.peer_filter,
        });
    }

    fn open_encrypted(io: Io, options: Options, encryption: Encryption) !Connection {
        var connection = try open_plaintext(io, options);
        mse.socket.initiate(io, connection.stream, .{
            .info_hash = encryption.info_hash,
            .level = encryption.settings.allowed_level,
            .timeout = options.timeout,
        }, encryption.state) catch |err| {
            connection.close(io);
            const failure = peer_failure(err);
            if (!negotiation_retryable(err)) return failure;
            const retry = mse.policy.retry_attempt(encryption.settings, .encrypted_handshake) orelse
                return failure;
            if (retry != .plaintext_handshake) return failure;
            if (encryption.pe_support_cache) |cache| cache.record(
                io,
                options.address,
                mse.policy.pe_support_after_failure(encryption.settings, .encrypted_handshake),
            );
            return open_plaintext(io, options);
        };
        connection.encryption = encryption.state;
        connection.attempt = .encrypted_handshake;
        return connection;
    }

    pub fn adopt(io: Io, stream: Io.net.Stream, options: Adoption) !Connection {
        errdefer stream.close(io);
        return .{
            .stream = stream,
            .filter_lease = if (options.peer_filter) |filter| try filter.register_tcp(io, .{
                .stream = stream,
                .peer_address = options.address,
            }) else null,
        };
    }

    pub fn channel_encryption(self: *const Connection) ?*mse.duplex.Duplex {
        return self.encryption;
    }

    pub fn handshake_failed(self: *const Connection, io: Io) void {
        const record = self.pe_support orelse return;
        const supported = mse.policy.pe_support_after_failure(record.settings, self.attempt);
        record.cache.record(io, record.address, supported);
    }

    pub fn close(self: *Connection, io: Io) void {
        if (self.closed) return;
        self.closed = true;
        if (self.encryption) |value| value.clear();
        if (self.filter_lease) |lease| lease.release();
        self.stream.close(io);
    }
};

pub const AcceptRecovery = enum { retry, back_off, fatal };
pub const accept_back_off_ms = 100;

pub fn accept_recovery(err: anyerror) AcceptRecovery {
    if (err == error.IpAddressBlocked or err == error.ConnectionCapacityExceeded) return .retry;
    if (!failure_scope.in_set(Io.net.Server.AcceptError, err)) return .fatal;
    return server_accept_recovery(@errorCast(err));
}

fn server_accept_recovery(err: Io.net.Server.AcceptError) AcceptRecovery {
    return switch (err) {
        error.ConnectionAborted, error.ProtocolFailure, error.BlockedByFirewall => .retry,
        error.ProcessFdQuotaExceeded,
        error.SystemFdQuotaExceeded,
        error.SystemResources,
        error.NetworkDown,
        error.WouldBlock,
        => .back_off,
        error.SocketNotListening, error.Unexpected, error.Canceled => .fatal,
    };
}

test "TCP peer: aborted accepts retry, exhausted descriptors back off, a closed socket ends" {
    try std.testing.expectEqual(AcceptRecovery.retry, accept_recovery(error.ConnectionAborted));
    try std.testing.expectEqual(AcceptRecovery.retry, accept_recovery(error.IpAddressBlocked));
    try std.testing.expectEqual(
        AcceptRecovery.back_off,
        accept_recovery(error.ProcessFdQuotaExceeded),
    );
    try std.testing.expectEqual(AcceptRecovery.back_off, accept_recovery(error.SystemResources));
    try std.testing.expectEqual(AcceptRecovery.fatal, accept_recovery(error.SocketNotListening));
    try std.testing.expectEqual(AcceptRecovery.fatal, accept_recovery(error.Canceled));
    try std.testing.expectEqual(AcceptRecovery.fatal, accept_recovery(error.Timeout));
}

pub const Incoming = struct {
    prefix: [peer_handshake.prefix_bytes_len]u8,
    encryption: ?*mse.duplex.Duplex = null,
};

pub const IncomingOptions = struct {
    settings: mse.policy.Settings,
    info_hashes: []const [20]u8,
    state: *mse.duplex.Duplex,
    timeout: Io.Timeout,
};

pub fn accept_incoming(io: Io, stream: Io.net.Stream, options: IncomingOptions) !Incoming {
    return accept_incoming_inner(io, .{ .tcp = stream }, options) catch |err|
        return peer_failure(err);
}

pub fn accept_incoming_utp(
    io: Io,
    stream: *utp_stream.Stream,
    options: IncomingOptions,
) !Incoming {
    return accept_incoming_inner(io, .{ .utp = stream }, options) catch |err|
        return peer_failure(err);
}

fn peer_failure(failure: anyerror) anyerror {
    return if (mse.socket.peer_error(failure)) error.InvalidHandshake else failure;
}

fn accept_incoming_inner(io: Io, link: mse.socket.Link, options: IncomingOptions) !Incoming {
    if (options.info_hashes.len == 0) return error.InvalidIncomingRoute;
    const timeout = options.timeout.toDeadline(io);
    var channel = link_channel(io, link, timeout);
    var detect: [mse.socket.detect_bytes_len]u8 = undefined;
    try channel.read_all(&detect);
    const attempt = mse.socket.classify(&detect);
    if (!mse.policy.accepts_incoming(options.settings, attempt)) return switch (attempt) {
        .plaintext_handshake => error.EncryptionRequired,
        .encrypted_handshake => error.EncryptionDisabled,
    };
    var result: Incoming = .{ .prefix = undefined };
    if (attempt == .plaintext_handshake) {
        @memcpy(result.prefix[0..detect.len], &detect);
        try channel.read_all(result.prefix[detect.len..]);
        _ = try peer_handshake.decode_prefix(&result.prefix);
        return result;
    }
    var lookup: SkeyLookup = .{ .info_hashes = options.info_hashes };
    errdefer options.state.clear();
    try mse.socket.respond_link(io, link, .{
        .prefix = &detect,
        .resolver = .{ .context = &lookup, .resolve = SkeyLookup.resolve },
        .level = options.settings.allowed_level,
        .prefer_rc4 = options.settings.prefer_rc4,
        .timeout = timeout,
    }, options.state);
    channel.encryption = options.state;
    try channel.read_all(&result.prefix);
    const decoded = try peer_handshake.decode_prefix(&result.prefix);
    if (!std.mem.eql(u8, &decoded.info_hash, &options.state.info_hash))
        return error.InfoHashMismatch;
    result.encryption = options.state;
    return result;
}

const SkeyLookup = struct {
    info_hashes: []const [20]u8,

    fn resolve(context: *anyopaque, route: [20]u8) anyerror![20]u8 {
        const self: *const SkeyLookup = @ptrCast(@alignCast(context));
        for (self.info_hashes) |info_hash| {
            const expected = mse.cipher.hash("req2", &info_hash, &.{});
            if (std.mem.eql(u8, &expected, &route)) return info_hash;
        }
        return error.UnknownTorrent;
    }
};

fn link_channel(io: Io, link: mse.socket.Link, timeout: Io.Timeout) tcp_module.Channel {
    var channel: tcp_module.Channel = .{
        .frame = &.{},
        .layout = .{ .piece_count = 0, .piece_length_bytes = 1, .last_piece_length_bytes = 0 },
    };
    switch (link) {
        .tcp => |stream| channel.network = .{ .io = io, .stream = stream, .timeout = timeout },
        .utp => |stream| {
            channel.utp = stream;
            channel.utp_timeout = timeout;
        },
    }
    return channel;
}

fn negotiation_retryable(failure: anyerror) bool {
    return switch (failure) {
        error.Canceled, error.Timeout, error.IpAddressBlocked => false,
        else => true,
    };
}

test {
    _ = mse;
    _ = proxy;
}

test "TCP peer: denied mapped destination precedes connect timeout and socket creation" {
    const io = testing_io;
    const filter = try std.testing.allocator.create(policy.Controller);
    defer std.testing.allocator.destroy(filter);
    in_place.assign_defaults(@TypeOf(filter.*), filter);
    _ = try filter.ban_peer(io, .{ .ip4 = .loopback(1) });
    const mapped = try Io.net.IpAddress.parse("::ffff:127.0.0.1", 1);
    try std.testing.expectError(error.IpAddressBlocked, Connection.open(io, .{
        .address = mapped,
        .timeout = .none,
        .peer_filter = filter,
    }));
    try std.testing.expectEqual(@as(u32, 0), filter.snapshot(io).tcp_connections);
}

test "TCP peer: connection owner releases registration before closing and close is idempotent" {
    const io = testing_io;
    const filter = try std.testing.allocator.create(policy.Controller);
    defer std.testing.allocator.destroy(filter);
    in_place.assign_defaults(@TypeOf(filter.*), filter);
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    const timeout = (Io.Timeout{ .duration = .{
        .clock = .awake,
        .raw = .fromMilliseconds(1000),
    } }).toDeadline(io);
    var connection = try Connection.open(io, .{
        .address = server.socket.address,
        .timeout = timeout,
        .peer_filter = filter,
    });
    defer connection.close(io);
    const remote = try deadline.accept(io, &server, timeout);
    defer remote.close(io);
    const copied_lease = connection.filter_lease.?;
    try std.testing.expectEqual(@as(u32, 1), filter.snapshot(io).tcp_connections);
    connection.close(io);
    try std.testing.expectEqual(@as(u32, 0), filter.snapshot(io).tcp_connections);
    try std.testing.expectError(error.InvalidIpFilterLease, copied_lease.check());
    const blocked = try filter.ban_peer(io, server.socket.address);
    try std.testing.expectEqual(@as(u64, 0), blocked.tcp_shutdown_attempts);
}

const test_timeout: Io.Timeout = .{
    .duration = .{ .clock = .awake, .raw = .fromSeconds(10) },
};
const test_payload_bytes_len = 40000;

fn test_channel(io: Io, stream: Io.net.Stream, encryption: ?*mse.duplex.Duplex) @import(
    "tcp.zig",
).Channel {
    return .{
        .network = .{ .io = io, .stream = stream, .timeout = test_timeout },
        .frame = &.{},
        .layout = .{ .piece_count = 0, .piece_length_bytes = 1, .last_piece_length_bytes = 0 },
        .encryption = encryption,
    };
}

fn test_payload() [test_payload_bytes_len]u8 {
    var bytes: [test_payload_bytes_len]u8 = undefined;
    for (&bytes, 0..) |*byte, index| byte.* = @truncate(index *% 31 +% 7);
    return bytes;
}

fn resolve_single(context: *anyopaque, route: [20]u8) anyerror![20]u8 {
    const info_hash: *const [20]u8 = @ptrCast(@alignCast(context));
    const expected = mse.cipher.hash("req2", info_hash, &.{});
    if (!std.mem.eql(u8, &expected, &route)) return error.UnknownTorrent;
    return info_hash.*;
}

fn encrypted_peer(io: Io, server: *Io.net.Server, info_hash: [20]u8) anyerror!void {
    const peer_wire = @import("../peer/handshake.zig");
    const stream = try deadline.accept(io, server, test_timeout);
    defer stream.close(io);
    var lookup = info_hash;
    var duplex: mse.duplex.Duplex = undefined;
    try mse.socket.respond(io, stream, .{
        .resolver = .{ .context = &lookup, .resolve = resolve_single },
        .level = .rc4,
        .timeout = test_timeout,
    }, &duplex);
    defer duplex.clear();
    if (duplex.mode != .rc4) return error.ExpectedRc4;
    var bytes: [peer_wire.handshake_bytes_len]u8 = undefined;
    const pending = duplex.take_pending(&bytes);
    try test_channel(io, stream, null).read_all(bytes[pending..]);
    const wire = bytes;
    duplex.receive(bytes[pending..]);
    if (pending < bytes.len and std.mem.eql(u8, wire[pending..], bytes[pending..]))
        return error.PlaintextOnWire;
    const remote = try peer_wire.decode_handshake(&bytes, .{ .info_hash = info_hash });
    const channel = test_channel(io, stream, &duplex);
    var reply = remote.handshake;
    reply.peer_id = @splat(5);
    try channel.write_all(try peer_wire.encode_handshake(reply, &bytes));
    try channel.write_all(&test_payload());
    var done: [4]u8 = undefined;
    try channel.read_all(&done);
    if (!std.mem.eql(u8, &done, "done")) return error.UnexpectedAcknowledgement;
}

test "TCP peer: forced RC4 both ends carries ciphertext and transparent peer wire bytes" {
    const io = testing_io;
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    const info_hash: [20]u8 = @splat(0x42);
    var remote = try io.concurrent(encrypted_peer, .{ io, &server, info_hash });
    defer remote.cancel(io) catch {};
    var state: mse.duplex.Duplex = undefined;
    var connection = try Connection.open(io, .{
        .address = server.socket.address,
        .timeout = test_timeout,
        .encryption = .{
            .settings = .{ .out_policy = .forced, .allowed_level = .rc4 },
            .info_hash = info_hash,
            .state = &state,
        },
    });
    defer connection.close(io);
    try std.testing.expectEqual(mse.policy.Attempt.encrypted_handshake, connection.attempt);
    try std.testing.expectEqual(mse.policy.Mode.rc4, connection.encryption.?.mode);
    try std.testing.expectEqual(&state, connection.channel_encryption().?);
    const channel = test_channel(io, connection.stream, connection.channel_encryption());
    const remote_handshake = try channel.exchange_handshake_features(.{
        .info_hash = info_hash,
        .peer_id = @splat(4),
    });
    try std.testing.expectEqualSlices(u8, &@as([20]u8, @splat(5)), &remote_handshake.peer_id);
    var received: [test_payload_bytes_len]u8 = undefined;
    try channel.read_all(&received);
    try std.testing.expectEqualSlices(u8, &test_payload(), &received);
    try channel.write_all("done");
    try remote.await(io);
}

fn plaintext_only_peer(io: Io, server: *Io.net.Server, connections: u8) anyerror!u8 {
    var plaintext_count: u8 = 0;
    for (0..connections) |_| {
        const stream = try deadline.accept(io, server, test_timeout);
        defer stream.close(io);
        var prefix: [mse.socket.detect_bytes_len]u8 = undefined;
        try test_channel(io, stream, null).read_all(&prefix);
        if (mse.socket.classify(&prefix) == .plaintext_handshake) plaintext_count += 1;
    }
    return plaintext_count;
}

test "TCP peer: enabled policy retries plaintext after a plaintext-only peer drops MSE" {
    const io = testing_io;
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    var remote = try io.concurrent(plaintext_only_peer, .{ io, &server, 2 });
    defer _ = remote.cancel(io) catch {};
    var state: mse.duplex.Duplex = undefined;
    var connection = try Connection.open(io, .{
        .address = server.socket.address,
        .timeout = test_timeout,
        .encryption = .{
            .settings = .{ .out_policy = .enabled },
            .info_hash = @splat(1),
            .state = &state,
        },
    });
    defer connection.close(io);
    try std.testing.expectEqual(mse.policy.Attempt.plaintext_handshake, connection.attempt);
    try std.testing.expect(connection.channel_encryption() == null);
    try test_channel(io, connection.stream, null).write_all(mse.socket.plaintext_header);
    try std.testing.expectEqual(@as(u8, 1), try remote.await(io));
}

test "TCP peer: forced policy never downgrades and disabled policy never encrypts" {
    const io = testing_io;
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    var remote = try io.concurrent(plaintext_only_peer, .{ io, &server, 1 });
    defer _ = remote.cancel(io) catch {};
    var state: mse.duplex.Duplex = undefined;
    const forced = Connection.open(io, .{
        .address = server.socket.address,
        .timeout = test_timeout,
        .encryption = .{
            .settings = .{ .out_policy = .forced },
            .info_hash = @splat(1),
            .state = &state,
        },
    });
    try std.testing.expect(std.meta.isError(forced));
    try std.testing.expectEqual(@as(u8, 0), try remote.await(io));
    try std.testing.expectError(error.Timeout, deadline.accept(io, &server, .{
        .duration = .{ .clock = .awake, .raw = .fromMilliseconds(100) },
    }));
    var plaintext = try io.concurrent(plaintext_only_peer, .{ io, &server, 1 });
    defer _ = plaintext.cancel(io) catch {};
    var connection = try Connection.open(io, .{
        .address = server.socket.address,
        .timeout = test_timeout,
        .encryption = .{
            .settings = .{ .out_policy = .disabled },
            .info_hash = @splat(1),
            .state = &state,
        },
    });
    defer connection.close(io);
    try std.testing.expect(connection.channel_encryption() == null);
    try test_channel(io, connection.stream, null).write_all(mse.socket.plaintext_header);
    try std.testing.expectEqual(@as(u8, 1), try plaintext.await(io));
}
