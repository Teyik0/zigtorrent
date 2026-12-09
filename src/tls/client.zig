const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const wire = @import("handshake.zig");
const crypto = @import("crypto.zig");
const record = @import("record.zig");
const chain = @import("../crypto/chain.zig");
const signatures = @import("../crypto/signature.zig");
const tcp = @import("../net/tcp_deadline.zig");
const Sha256 = std.crypto.hash.sha2.Sha256;

pub const Workspace = struct {
    incoming: [record.record_bytes_max]u8,
    outgoing: [record.record_bytes_max]u8,
    plaintext: [record.ciphertext_bytes_max]u8,
    hello: [1024]u8,
    messages: wire.Deframer = .{},
    certificates: [chain.chain_max * chain.certificate_bytes_max]u8,
    spans: [chain.chain_max]chain.Span,
    verification: chain.Workspace,
};
pub const Options = struct {
    address: Io.net.IpAddress,
    hostname: []const u8,
    roots: chain.Certificates,
    timeout: Io.Timeout,
    write_transport: ?*const fn (Io, Io.net.Stream, []const u8, Io.Timeout) anyerror!void = null,
};
const State = enum { hello, extensions, certificate, signature, finished, ready, closed };
pub const handshake_records_max = 8192;
pub const handshake_bytes_max = 4 * 1024 * 1024;

pub const Connection = struct {
    io: Io,
    stream: Io.net.Stream,
    options: Options,
    workspace: *Workspace,
    state: State = .hello,
    transcript: Sha256 = .init(.{}),
    session: [32]u8,
    private_key: [32]u8,
    peer_key: signatures.Key = undefined,
    secrets: crypto.Handshake = undefined,
    send: record.Cipher = undefined,
    receive: record.Cipher = undefined,
    send_secret: crypto.Secret = undefined,
    receive_secret: crypto.Secret = undefined,
    wire_bytes: usize = 0,
    records: usize = 0,
    changes: usize = 0,
    post_messages: usize = 0,
    key_updates: usize = 0,
    pending_offset: usize = 0,
    pending_len: usize = 0,
    close_received: bool = false,

    pub fn connect(io: Io, options: Options, workspace: *Workspace) !Connection {
        if (options.roots.spans.len == 0) return error.TlsTrustRequired;
        const stream = try tcp.connect(io, options.address, options.timeout);
        return handshake_stream(io, stream, options, workspace);
    }

    pub fn adopt_stream(
        io: Io,
        stream: Io.net.Stream,
        options: Options,
        workspace: *Workspace,
    ) !Connection {
        validate_adoption(io, options) catch |err| {
            stream.close(io);
            return err;
        };
        return handshake_stream(io, stream, options, workspace);
    }

    fn handshake_stream(
        io: Io,
        stream: Io.net.Stream,
        options: Options,
        workspace: *Workspace,
    ) !Connection {
        var result: Connection = .{
            .io = io,
            .stream = stream,
            .options = options,
            .workspace = workspace,
            .session = undefined,
            .private_key = undefined,
        };
        errdefer result.close();
        in_place.assign_defaults(@TypeOf(workspace.messages), &workspace.messages);
        io.random(&result.session);
        io.random(&result.private_key);
        var random: [32]u8 = undefined;
        io.random(&random);
        const hello = try wire.client_hello(.{
            .hostname = options.hostname,
            .random = random,
            .session_id = result.session,
            .public_key = std.crypto.dh.X25519.recoverPublicKey(result.private_key),
        }, &workspace.hello);
        result.transcript.update(hello);
        try result.send_plain(22, hello);
        try result.send_plain(20, &.{1});
        while (result.state != .ready) {
            const packet = try result.read_record();
            if (packet[0] == 20) {
                try result.compatibility(packet);
                continue;
            }
            const protected = result.state != .hello;
            const inner = if (protected)
                try result.receive.open(packet, &workspace.plaintext)
            else
                record.Inner{ .kind = packet[0], .bytes = packet[5..] };
            if (inner.kind == 21) return error.TlsPeerAlert;
            if (inner.kind != 22) return error.TlsUnexpectedMessage;
            try result.handshake_bytes(inner.bytes, protected);
        }
        std.crypto.secureZero(u8, &result.private_key);
        std.crypto.secureZero(u8, std.mem.asBytes(&result.secrets));
        return result;
    }

    pub fn shutdown(self: *Connection) !void {
        if (self.state != .ready) return error.TlsUnexpectedMessage;
        const packet = try self.send.seal(21, &.{ 1, 0 }, &self.workspace.outgoing);
        try self.write_all(packet);
        self.state = .closed;
    }

    pub fn close(self: *Connection) void {
        self.stream.close(self.io);
        std.crypto.secureZero(u8, &self.private_key);
        std.crypto.secureZero(u8, std.mem.asBytes(&self.secrets));
        std.crypto.secureZero(u8, std.mem.asBytes(&self.send));
        std.crypto.secureZero(u8, std.mem.asBytes(&self.receive));
        std.crypto.secureZero(u8, &self.send_secret);
        std.crypto.secureZero(u8, &self.receive_secret);
        std.crypto.secureZero(u8, &self.workspace.plaintext);
        self.state = .closed;
    }

    fn hash(self: *const Connection) [32]u8 {
        var copy = self.transcript;
        return copy.finalResult();
    }

    fn handshake_bytes(self: *Connection, bytes: []const u8, protected: bool) !void {
        var offset: usize = 0;
        while (offset < bytes.len) {
            const fed = try self.workspace.messages.feed(bytes[offset..]);
            offset += fed.consumed;
            if (fed.message) |message| {
                const key_change = self.state == .hello or self.state == .finished;
                try self.handshake_message(message, protected);
                self.workspace.messages.release();
                if (key_change and offset != bytes.len) return error.TlsUnexpectedMessage;
            }
        }
    }

    fn handshake_message(self: *Connection, message: wire.Message, protected: bool) !void {
        if ((self.state == .hello) == protected) return error.TlsUnexpectedMessage;
        switch (self.state) {
            .hello => {
                if (message.kind != 2) return error.TlsUnexpectedMessage;
                const server = try wire.parse_server_hello(message.body, self.session);
                var shared = try std.crypto.dh.X25519.scalarmult(
                    self.private_key,
                    server.public_key,
                );
                defer std.crypto.secureZero(u8, &shared);
                if (std.mem.allEqual(u8, &shared, 0)) return error.TlsInvalidKeyShare;
                self.transcript.update(message.encoded);
                self.secrets = crypto.handshake(shared, self.hash());
                self.send = .init(self.secrets.client);
                self.receive = .init(self.secrets.server);
                self.state = .extensions;
                return;
            },
            .extensions => {
                if (message.kind != 8) return error.TlsUnexpectedMessage;
                try wire.parse_encrypted_extensions_for(message.body, .{
                    .server_name = wire.server_name_enabled(self.options.hostname),
                });
                self.state = .certificate;
            },
            .certificate => {
                if (message.kind != 11) return error.TlsUnexpectedMessage;
                try self.verify_certificates(message.body);
                self.state = .signature;
            },
            .signature => {
                if (message.kind != 15) return error.TlsUnexpectedMessage;
                try self.verify_signature(message.body);
                self.state = .finished;
            },
            .finished => {
                if (message.kind != 20) return error.TlsUnexpectedMessage;
                return self.finish(message);
            },
            else => return error.TlsUnexpectedMessage,
        }
        self.transcript.update(message.encoded);
    }

    fn verify_certificates(self: *Connection, body: []const u8) !void {
        const certificates = try wire.parse_certificate(
            body,
            &self.workspace.certificates,
            &self.workspace.spans,
        );
        const now = Io.Clock.real.now(self.io).toSeconds();
        if (now < 0) return error.InvalidCertificateTime;
        const verified = try chain.verify(.{
            .chain = certificates,
            .roots = self.options.roots,
            .hostname = self.options.hostname,
            .now_sec = @intCast(now),
        }, &self.workspace.verification);
        self.peer_key = verified.public_key;
    }

    fn verify_signature(self: *Connection, body: []const u8) !void {
        const signature = try wire.parse_certificate_verify(body);
        const spaces: [64]u8 = @splat(32);
        const prefix = spaces ++ "TLS 1.3, server CertificateVerify" ++ "\x00";
        const signed = prefix ++ self.hash();
        signatures.verify(.{
            .algorithm = try wire.signature_algorithm(signature.algorithm, self.peer_key),
            .key = self.peer_key,
            .message = signed,
            .signature = signature.signature,
        }) catch |err| {
            return switch (err) {
                error.AlgorithmKeyMismatch => error.TlsUnsupportedNegotiation,
                error.InvalidPublicKey,
                error.InvalidRsaExponent,
                error.UnsupportedRsaModulus,
                => error.CertificatePublicKeyInvalid,
                else => error.CertificateSignatureInvalid,
            };
        };
    }

    fn finish(self: *Connection, message: wire.Message) !void {
        const actual = try wire.parse_finished(message.body);
        const expected = crypto.finished(self.secrets.server, self.hash());
        if (!std.crypto.timing_safe.eql([32]u8, actual, expected)) return error.TlsFinishedInvalid;
        self.transcript.update(message.encoded);
        var application = crypto.application(self.secrets.master, self.hash());
        defer std.crypto.secureZero(u8, std.mem.asBytes(&application));
        const client_finished = crypto.finished(self.secrets.client, self.hash());
        var buffer: [36]u8 = undefined;
        const encoded = try wire.encode_finished(client_finished, &buffer);
        const packet = try self.send.seal(22, encoded, &self.workspace.outgoing);
        try self.write_all(packet);
        self.send_secret = application.client;
        self.receive_secret = application.server;
        self.send = .init(application.client);
        self.receive = .init(application.server);
        self.state = .ready;
    }

    fn compatibility(self: *Connection, packet: []const u8) !void {
        if (self.state == .ready or self.changes == 2 or packet.len != 6 or packet[5] != 1) {
            return error.TlsUnexpectedMessage;
        }
        self.changes += 1;
    }

    fn read_record(self: *Connection) ![]const u8 {
        const handshake = self.state != .ready;
        if (handshake and self.records == handshake_records_max) return error.TlsRecordLimit;
        try self.read_exact(self.workspace.incoming[0..5]);
        const header = self.workspace.incoming[0..5];
        if (header[1] != 3 or header[2] != 3) return error.TlsInvalidRecord;
        const length = std.mem.readInt(u16, header[3..5], .big);
        if (length > record.ciphertext_bytes_max) return error.TlsInvalidRecord;
        const wire_length = 5 + @as(usize, length);
        if (handshake) {
            if (wire_length > handshake_bytes_max - self.wire_bytes) return error.TlsRecordLimit;
            self.wire_bytes += wire_length;
            self.records += 1;
        }
        try self.read_exact(self.workspace.incoming[5..][0..length]);
        return self.workspace.incoming[0 .. 5 + @as(usize, length)];
    }

    fn read_exact(self: *Connection, output: []u8) !void {
        var offset: usize = 0;
        while (offset < output.len) {
            var slices = [_][]u8{output[offset..]};
            const result = try self.io.operateTimeout(.{ .net_read = .{
                .socket_handle = self.stream.socket.handle,
                .data = &slices,
            } }, self.options.timeout);
            const count = (try result.net_read).data_len;
            if (count == 0) return error.TlsConnectionTruncated;
            offset += count;
        }
    }

    fn write_all(self: *Connection, bytes: []const u8) !void {
        if (self.options.write_transport) |transport_write|
            return transport_write(self.io, self.stream, bytes, self.options.timeout);
        var offset: usize = 0;
        while (offset < bytes.len) {
            const result = try self.io.operateTimeout(.{ .net_write = .{
                .socket_handle = self.stream.socket.handle,
                .data = &.{bytes[offset..]},
                .header = &.{},
            } }, self.options.timeout);
            const count = try result.net_write;
            if (count == 0) return error.EndOfStream;
            offset += count;
        }
    }

    fn send_plain(self: *Connection, kind: u8, bytes: []const u8) !void {
        if (bytes.len > record.plaintext_bytes_max) return error.TlsInvalidRecord;
        const output = &self.workspace.outgoing;
        output[0] = kind;
        output[1] = 3;
        output[2] = 3;
        std.mem.writeInt(u16, output[3..5], @intCast(bytes.len), .big);
        @memcpy(output[5..][0..bytes.len], bytes);
        try self.write_all(output[0 .. 5 + bytes.len]);
    }

    pub fn write(self: *Connection, bytes: []const u8) !void {
        if (self.state != .ready or self.close_received) return error.TlsUnexpectedMessage;
        var offset: usize = 0;
        while (offset < bytes.len) {
            const count = @min(bytes.len - offset, record.plaintext_bytes_max);
            const packet = try self.send.seal(
                23,
                bytes[offset..][0..count],
                &self.workspace.outgoing,
            );
            try self.write_all(packet);
            offset += count;
        }
    }

    pub fn read(self: *Connection, output: []u8) !usize {
        if (self.state != .ready) return error.TlsUnexpectedMessage;
        if (output.len == 0) return 0;
        while (self.pending_offset == self.pending_len) {
            if (self.close_received) return 0;
            const packet = try self.read_record();
            const inner = try self.receive.open(packet, &self.workspace.plaintext);
            if (inner.kind == 21) {
                if (inner.bytes.len != 2 or inner.bytes[1] != 0) return error.TlsPeerAlert;
                self.close_received = true;
                return 0;
            }
            if (inner.kind == 22) {
                try self.post_handshake(inner.bytes);
                continue;
            }
            if (inner.kind != 23 or self.workspace.messages.length != 0) {
                return error.TlsUnexpectedMessage;
            }
            self.pending_offset = 0;
            self.pending_len = inner.bytes.len;
        }
        const count = @min(output.len, self.pending_len - self.pending_offset);
        @memcpy(output[0..count], self.workspace.plaintext[self.pending_offset..][0..count]);
        self.pending_offset += count;
        return count;
    }

    fn key_update(self: *Connection, body: []const u8) !void {
        if (body.len != 1 or body[0] > 1 or self.key_updates == 8) {
            return error.TlsUnexpectedMessage;
        }
        self.key_updates += 1;
        self.receive_secret = crypto.update(self.receive_secret);
        self.receive = .init(self.receive_secret);
        if (body[0] == 1) {
            const packet = try self.send.seal(22, &.{ 24, 0, 0, 1, 0 }, &self.workspace.outgoing);
            try self.write_all(packet);
            self.send_secret = crypto.update(self.send_secret);
            self.send = .init(self.send_secret);
        }
    }

    fn post_handshake(self: *Connection, bytes: []const u8) !void {
        var offset: usize = 0;
        while (offset < bytes.len) {
            const fed = try self.workspace.messages.feed(bytes[offset..]);
            offset += fed.consumed;
            if (fed.message) |message| {
                if (self.post_messages == 16) return error.TlsUnexpectedMessage;
                if (message.kind == 24) {
                    if (offset != bytes.len) return error.TlsUnexpectedMessage;
                    try self.key_update(message.body);
                } else if (message.kind == 4) {
                    try validate_ticket(message.body);
                } else return error.TlsUnexpectedMessage;
                self.post_messages += 1;
                self.workspace.messages.release();
            }
        }
    }
};

fn validate_adoption(io: Io, options: Options) !void {
    try io.checkCancel();
    if (options.roots.spans.len == 0) return error.TlsTrustRequired;
    const finish = switch (options.timeout) {
        .deadline => |value| value,
        else => return error.InvalidDeadline,
    };
    if (finish.clock != .awake) return error.InvalidDeadline;
    if (finish.raw.nanoseconds <= Io.Clock.awake.now(io).nanoseconds)
        return error.Timeout;
}

fn validate_ticket(body: []const u8) !void {
    if (body.len < 13 or body.len > 8192) return error.TlsInvalidHandshake;
    if (std.mem.readInt(u32, body[0..4], .big) > 604800) return error.TlsInvalidHandshake;
    const nonce_end = 9 + @as(usize, body[8]);
    if (nonce_end + 2 > body.len) return error.TlsInvalidHandshake;
    const length = std.mem.readInt(u16, body[nonce_end..][0..2], .big);
    if (length == 0 or length > 4096) return error.TlsInvalidHandshake;
    const end = nonce_end + 2 + length;
    if (end + 2 > body.len) return error.TlsInvalidHandshake;
    const extensions = std.mem.readInt(u16, body[end..][0..2], .big);
    if (extensions != body.len - end - 2) return error.TlsInvalidHandshake;
}

test "TLS client: malformed ticket messages and missing trust fail explicitly" {
    try std.testing.expectError(error.TlsInvalidHandshake, validate_ticket(&.{}));
    var workspace: Workspace = undefined;
    try std.testing.expectError(error.TlsTrustRequired, Connection.connect(testing_io, .{
        .address = .{ .ip4 = .loopback(1) },
        .hostname = "localhost",
        .roots = .{ .bytes = &.{}, .spans = &.{} },
        .timeout = .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(1) } },
    }, &workspace));
}

test "TLS client: adopted streams close on invalid or expired absolute deadlines" {
    const io = testing_io;
    var server = try @import("../net/tcp_listener.zig").listen(io, .{
        .address = .{ .ip4 = .loopback(0) },
    });
    defer server.deinit(io);
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var spans: [chain.roots_max]chain.Span = undefined;
    const roots = try @import("../crypto/trust_bundle.zig").parse(
        @embedFile("../crypto/testing/public_chains/letsencrypt-x1-root.der"),
        &spans,
    );
    const timeout: Io.Timeout = .{ .duration = .{
        .clock = .awake,
        .raw = .fromSeconds(1),
    } };
    const rejected = [_]Io.Timeout{
        .none,
        timeout,
        .{ .deadline = .{ .clock = .awake, .raw = .fromNanoseconds(0) } },
    };
    for (rejected, 0..) |candidate, index| {
        const client = try tcp.connect(io, server.socket.address, timeout);
        const accepted = try server.accept(io);
        defer accepted.close(io);
        const result = Connection.adopt_stream(io, client, .{
            .address = server.socket.address,
            .hostname = "localhost",
            .roots = roots,
            .timeout = candidate,
        }, workspace);
        try std.testing.expectError(if (index == 2) error.Timeout else error.InvalidDeadline, result);
        var bytes: [1]u8 = undefined;
        var slices = [_][]u8{&bytes};
        const read = try io.operateTimeout(.{ .net_read = .{
            .socket_handle = accepted.socket.handle,
            .data = &slices,
        } }, timeout);
        try std.testing.expectEqual(@as(usize, 0), (try read.net_read).data_len);
    }
}

test "TLS client: KeyUpdate changes the receive epoch and rejects exhausted updates" {
    var workspace: Workspace = undefined;
    in_place.assign_defaults(@TypeOf(workspace.messages), &workspace.messages);
    var connection: Connection = .{
        .io = testing_io,
        .stream = undefined,
        .options = undefined,
        .workspace = &workspace,
        .session = @splat(0),
        .private_key = @splat(0),
        .state = .ready,
        .receive_secret = @splat(1),
    };
    const expected = crypto.update(connection.receive_secret);
    try connection.post_handshake(&.{ 24, 0, 0, 1, 0 });
    var peer = record.Cipher.init(expected);
    var packet: [64]u8 = undefined;
    var output: [64]u8 = undefined;
    const encoded = try peer.seal(23, "updated", &packet);
    const opened = try connection.receive.open(encoded, &output);
    try std.testing.expectEqualStrings("updated", opened.bytes);
    connection.key_updates = 8;
    const before = connection.receive_secret;
    try std.testing.expectError(error.TlsUnexpectedMessage, connection.key_update(&.{0}));
    try std.testing.expectEqual(before, connection.receive_secret);
}

test "TLS client: caller transport receives records and preserves write failures" {
    const Audit = struct {
        var calls: u32 = 0;

        fn capture(_: Io, stream: Io.net.Stream, bytes: []const u8, timeout: Io.Timeout) !void {
            try std.testing.expectEqual(@as(u16, 42), stream.socket.address.getPort());
            try std.testing.expectEqualStrings("record", bytes);
            try std.testing.expect(timeout == .none);
            calls += 1;
        }

        fn reject(_: Io, _: Io.net.Stream, _: []const u8, _: Io.Timeout) !void {
            return error.TransportDeadline;
        }
    };
    var workspace: Workspace = undefined;
    var connection: Connection = .{
        .io = testing_io,
        .stream = .{ .socket = .{
            .handle = @import("../net/fake_socket.zig").unused(),
            .address = .{ .ip4 = .loopback(42) },
        } },
        .options = .{
            .address = .{ .ip4 = .loopback(42) },
            .hostname = "localhost",
            .roots = .{ .bytes = &.{}, .spans = &.{} },
            .timeout = .none,
            .write_transport = Audit.capture,
        },
        .workspace = &workspace,
        .session = @splat(0),
        .private_key = @splat(0),
    };
    Audit.calls = 0;
    try connection.write_all("record");
    try std.testing.expectEqual(@as(u32, 1), Audit.calls);
    connection.options.write_transport = Audit.reject;
    try std.testing.expectError(error.TransportDeadline, connection.write_all("record"));
}

fn test_connection(workspace: *Workspace, stream: Io.net.Stream) Connection {
    in_place.assign_defaults(@TypeOf(workspace.messages), &workspace.messages);
    return .{
        .io = testing_io,
        .stream = stream,
        .options = .{
            .address = .{ .ip4 = .loopback(1) },
            .hostname = "localhost",
            .roots = .{ .bytes = &.{}, .spans = &.{} },
            .timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(5) } },
        },
        .workspace = workspace,
        .session = @splat(2),
        .private_key = @splat(9),
    };
}

test "TLS client: handshake record and byte caps never limit an established connection" {
    const io = testing_io;
    var server = try @import("../net/tcp_listener.zig").listen(io, .{
        .address = .{ .ip4 = .loopback(0) },
    });
    defer server.deinit(io);
    const timeout: Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(5) } };
    const stream = try tcp.connect(io, server.socket.address, timeout);
    defer stream.close(io);
    const accepted = try server.accept(io);
    defer accepted.close(io);
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var connection = test_connection(workspace, stream);
    connection.state = .ready;
    connection.records = handshake_records_max;
    connection.wire_bytes = handshake_bytes_max;
    const secret: crypto.Secret = @splat(4);
    connection.receive = .init(secret);
    var peer = record.Cipher.init(secret);
    var packet: [64]u8 = undefined;
    const sealed = try peer.seal(23, "after the caps", &packet);
    const written = try io.operateTimeout(.{ .net_write = .{
        .socket_handle = accepted.socket.handle,
        .data = &.{sealed},
        .header = &.{},
    } }, timeout);
    try std.testing.expectEqual(sealed.len, try written.net_write);
    var output: [32]u8 = undefined;
    const count = try connection.read(&output);
    try std.testing.expectEqualStrings("after the caps", output[0..count]);
    try std.testing.expectEqual(@as(usize, handshake_records_max), connection.records);
}

test "TLS client: plaintext handshake bytes after ServerHello reject at the key change" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var connection = test_connection(workspace, undefined);
    var message: [122 + 5]u8 = undefined;
    message[0..4].* = .{ 2, 0, 0, 118 };
    message[4..6].* = .{ 3, 3 };
    @memset(message[6..38], 7);
    message[38] = 32;
    message[39..71].* = connection.session;
    message[71..76].* = .{ 0x13, 0x01, 0, 0, 46 };
    message[76..82].* = .{ 0, 43, 0, 2, 3, 4 };
    message[82..90].* = .{ 0, 51, 0, 36, 0, 29, 0, 32 };
    message[90..122].* = std.crypto.dh.X25519.recoverPublicKey(@splat(5));
    message[122..127].* = .{ 8, 0, 0, 2, 0 };
    try std.testing.expectError(
        error.TlsUnexpectedMessage,
        connection.handshake_bytes(&message, false),
    );
    try std.testing.expectEqual(State.extensions, connection.state);
    connection.state = .hello;
    connection.transcript = .init(.{});
    try connection.handshake_bytes(message[0..122], false);
    try std.testing.expectEqual(State.extensions, connection.state);
}
