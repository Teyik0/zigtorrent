const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const wire = @import("handshake.zig");
const mutual_wire = @import("mutual_wire.zig");
const crypto = @import("crypto.zig");
const record = @import("record.zig");
const peer_identity = @import("peer_identity.zig");
const chain = @import("../crypto/chain.zig");
const signatures = @import("../crypto/signature.zig");
const key_exchange = @import("key_exchange.zig");
const Sha256 = std.crypto.hash.sha2.Sha256;

pub const handshake_records_max = 64;
pub const message_bytes_max = 4 + 4 + peer_identity.chain_bytes_max +
    5 * peer_identity.chain_len_max;
pub const post_handshake_messages_max = 16;
pub const key_updates_max = 64;

pub const Workspace = struct {
    incoming: [record.record_bytes_max]u8,
    outgoing: [record.record_bytes_max]u8,
    plaintext: [record.ciphertext_bytes_max]u8,
    message: [message_bytes_max]u8,
    messages: wire.Deframer,
    certificates: [chain.chain_max * chain.certificate_bytes_max]u8,
    spans: [chain.chain_max]chain.Span,
    verification: chain.Workspace,
};

pub const PeerTrust = struct {
    roots: chain.Certificates,
    expected_name: []const u8,
};

pub const ServerContext = struct {
    slot: u32,
    trust: PeerTrust,
    identity: *const peer_identity.Identity,
};

pub const SelectFn = *const fn (
    context: *const anyopaque,
    server_name: ?[]const u8,
) anyerror!ServerContext;

pub const Selector = struct {
    context: *const anyopaque,
    select: SelectFn,
};

pub const ClientOptions = struct {
    server_name: []const u8,
    trust: PeerTrust,
    identity: ?*const peer_identity.Identity,
    timeout: Io.Timeout,
    now_sec: ?u64 = null,
    key_share_group: mutual_wire.Group = .x25519,
};

pub const ServerOptions = struct {
    selector: Selector,
    timeout: Io.Timeout,
    now_sec: ?u64 = null,
    groups: []const mutual_wire.Group = &mutual_wire.groups_default,
};

const HelloIdentity = struct { random: [32]u8, session: [32]u8 };

const Reply = struct { message: wire.Message, parsed: mutual_wire.ServerReply };

pub const Role = enum { client, server };
const State = enum { handshake, ready, closed };

pub const Connection = struct {
    io: Io,
    stream: Io.net.Stream,
    timeout: Io.Timeout,
    workspace: *Workspace,
    role: Role,
    now_sec: ?u64,
    state: State = .handshake,
    slot: u32 = 0,
    transcript: Sha256 = .init(.{}),
    secrets: crypto.Handshake = undefined,
    send: record.Cipher = undefined,
    receive: record.Cipher = undefined,
    send_secret: crypto.Secret = undefined,
    receive_secret: crypto.Secret = undefined,
    send_protected: bool = false,
    receive_protected: bool = false,
    leftover: []const u8 = &.{},
    peer_key: signatures.Key = undefined,
    records: u32 = 0,
    changes: u8 = 0,
    post_messages: u8 = 0,
    key_updates: u8 = 0,
    pending_offset: usize = 0,
    pending_len: usize = 0,
    close_received: std.atomic.Value(bool) = .init(false),
    send_closed: bool = false,
    key_update_requested: std.atomic.Value(bool) = .init(false),

    fn init(
        io: Io,
        stream: Io.net.Stream,
        role: Role,
        timeout: Io.Timeout,
        workspace: *Workspace,
    ) Connection {
        in_place.assign_defaults(@TypeOf(workspace.messages), &workspace.messages);
        return .{
            .io = io,
            .stream = stream,
            .timeout = timeout,
            .workspace = workspace,
            .role = role,
            .now_sec = null,
        };
    }

    pub fn client(
        io: Io,
        stream: Io.net.Stream,
        options: ClientOptions,
        workspace: *Workspace,
    ) !Connection {
        var result = init(io, stream, .client, options.timeout, workspace);
        result.now_sec = options.now_sec;
        result.client_handshake(options) catch |err| {
            result.fail(err);
            return err;
        };
        result.finish_handshake();
        return result;
    }

    pub fn server(
        io: Io,
        stream: Io.net.Stream,
        options: ServerOptions,
        workspace: *Workspace,
    ) !Connection {
        var result = init(io, stream, .server, options.timeout, workspace);
        result.now_sec = options.now_sec;
        result.server_handshake(options) catch |err| {
            result.fail(err);
            return err;
        };
        result.finish_handshake();
        return result;
    }

    fn finish_handshake(self: *Connection) void {
        std.crypto.secureZero(u8, std.mem.asBytes(&self.secrets));
        self.state = .ready;
    }

    fn fail(self: *Connection, failure: anyerror) void {
        if (failure != error.TlsPeerAlert) self.send_alert(alert_for(failure));
        self.close();
    }

    fn client_handshake(self: *Connection, options: ClientOptions) !void {
        var hello: HelloIdentity = undefined;
        self.io.random(&hello.random);
        self.io.random(&hello.session);
        var exchange = try key_exchange.Exchange.generate(self.io, options.key_share_group);
        defer exchange.clear();
        try self.send_client_hello(options, hello, &exchange, &.{});
        try self.send_plain(20, &.{1});
        var reply = try self.receive_server_hello(hello.session);
        if (reply.parsed == .retry) {
            try self.accept_retry(options, hello, &exchange, reply);
            reply = try self.receive_server_hello(hello.session);
            if (reply.parsed == .retry) return error.TlsUnexpectedMessage;
        }
        const accepted = reply.parsed.hello;
        if (accepted.group != exchange.group) return error.TlsUnsupportedNegotiation;
        var shared = try exchange.shared(accepted.key());
        defer std.crypto.secureZero(u8, &shared);
        try self.derive_handshake(shared, reply.message.encoded);
        try self.client_flight(options);
    }

    fn send_client_hello(
        self: *Connection,
        options: ClientOptions,
        hello: HelloIdentity,
        exchange: *const key_exchange.Exchange,
        cookie: []const u8,
    ) !void {
        const encoded = try mutual_wire.client_hello(.{
            .server_name = options.server_name,
            .random = hello.random,
            .session_id = hello.session,
            .share = exchange.share,
            .cookie = cookie,
        }, &self.workspace.message);
        self.transcript.update(encoded);
        try self.send_plain(22, encoded);
    }

    fn receive_server_hello(self: *Connection, session: [32]u8) !Reply {
        const message = try self.expect_message(mutual_wire.kind_server_hello);
        return .{ .message = message, .parsed = try mutual_wire.parse_server_hello(
            message.body,
            session,
        ) };
    }

    fn accept_retry(
        self: *Connection,
        options: ClientOptions,
        hello: HelloIdentity,
        exchange: *key_exchange.Exchange,
        reply: Reply,
    ) !void {
        const retry = reply.parsed.retry;
        if (retry.group == exchange.group) return error.TlsUnsupportedNegotiation;
        if (self.leftover.len != 0) return error.TlsUnexpectedMessage;
        self.restart_transcript();
        self.transcript.update(reply.message.encoded);
        exchange.clear();
        exchange.* = try key_exchange.Exchange.generate(self.io, retry.group);
        try self.send_client_hello(options, hello, exchange, retry.cookie);
    }

    fn restart_transcript(self: *Connection) void {
        const digest = self.hash();
        self.transcript = .init(.{});
        self.transcript.update(&.{ mutual_wire.message_hash_kind, 0, 0, 32 });
        self.transcript.update(&digest);
    }

    fn client_flight(self: *Connection, options: ClientOptions) !void {
        const extensions = try self.expect_message(mutual_wire.kind_encrypted_extensions);
        try wire.parse_encrypted_extensions_for(extensions.body, .{ .server_name = true });
        self.transcript.update(extensions.encoded);
        var message = try self.next_message();
        var requested = false;
        if (message.kind == mutual_wire.kind_certificate_request) {
            const scheme: ?u16 = if (options.identity) |identity| identity.scheme() else null;
            try mutual_wire.parse_certificate_request(message.body, scheme);
            self.transcript.update(message.encoded);
            requested = true;
            message = try self.next_message();
        }
        try self.receive_peer_credentials(message, options.trust, true);
        try self.receive_finished(self.secrets.server);
        if (self.leftover.len != 0) return error.TlsUnexpectedMessage;
        var application = crypto.application(self.secrets.master, self.hash());
        defer std.crypto.secureZero(u8, std.mem.asBytes(&application));
        if (requested) try self.send_credentials(options.identity, false);
        try self.send_finished(self.secrets.client);
        self.install_send(application.client);
        self.install_receive(application.server);
    }

    fn server_handshake(self: *Connection, options: ServerOptions) !void {
        const hello_message = try self.expect_message(mutual_wire.kind_client_hello);
        var hello = try mutual_wire.parse_client_hello(hello_message.body);
        self.transcript.update(hello_message.encoded);
        const context = options.selector.select(options.selector.context, hello.server_name) catch
            return error.TlsUnknownServerName;
        self.slot = context.slot;
        if (!hello.offers_scheme(context.identity.scheme())) return error.TlsUnsupportedNegotiation;
        const choice = try mutual_wire.choose_group(&hello, options.groups);
        if (choice.retry) hello = try self.request_retry(&hello, choice.group);
        var exchange = try key_exchange.Exchange.generate(self.io, choice.group);
        defer exchange.clear();
        const peer_share = hello.share(choice.group) orelse return error.TlsInvalidHandshake;
        var shared = try exchange.shared(peer_share);
        defer std.crypto.secureZero(u8, &shared);
        var random: [32]u8 = undefined;
        self.io.random(&random);
        const server_hello = try mutual_wire.server_hello(.{
            .random = random,
            .session_id = hello.session(),
            .share = exchange.share,
        }, &self.workspace.message);
        try self.send_plain(22, server_hello);
        if (!choice.retry and hello.session_id_len != 0) try self.send_plain(20, &.{1});
        try self.derive_handshake(shared, server_hello);
        try self.server_flight(hello.server_name != null, context);
    }

    fn request_retry(
        self: *Connection,
        first: *const mutual_wire.ClientHello,
        group: mutual_wire.Group,
    ) !mutual_wire.ClientHello {
        const session = first.session_id;
        const session_len = first.session_id_len;
        const name_digest = digest_name(first.server_name);
        if (self.leftover.len != 0) return error.TlsUnexpectedMessage;
        self.restart_transcript();
        const retry = try mutual_wire.retry_request(.{
            .session_id = first.session(),
            .group = group,
        }, &self.workspace.message);
        self.transcript.update(retry);
        try self.send_plain(22, retry);
        if (session_len != 0) try self.send_plain(20, &.{1});
        const message = try self.expect_message(mutual_wire.kind_client_hello);
        const second = try mutual_wire.parse_client_hello(message.body);
        if (!std.mem.eql(u8, second.session(), session[0..session_len])) {
            return error.TlsInvalidHandshake;
        }
        const second_digest = digest_name(second.server_name);
        if (!std.mem.eql(u8, &second_digest, &name_digest)) return error.TlsInvalidHandshake;
        if (second.share(group) == null) return error.TlsInvalidHandshake;
        self.transcript.update(message.encoded);
        return second;
    }

    fn server_flight(self: *Connection, named: bool, context: ServerContext) !void {
        const extensions = try mutual_wire.encrypted_extensions(named, &self.workspace.message);
        try self.send_handshake(extensions);
        try self.send_handshake(try mutual_wire.certificate_request(&self.workspace.message));
        try self.send_credentials(context.identity, true);
        try self.send_finished(self.secrets.server);
        var application = crypto.application(self.secrets.master, self.hash());
        defer std.crypto.secureZero(u8, std.mem.asBytes(&application));
        self.install_send(application.server);
        const message = try self.next_message();
        if (message.kind != mutual_wire.kind_certificate) return error.TlsUnexpectedMessage;
        if (try mutual_wire.certificate_list_empty(message.body)) {
            return error.TlsCertificateRequired;
        }
        try self.receive_peer_credentials(message, context.trust, false);
        try self.receive_finished(self.secrets.client);
        if (self.leftover.len != 0) return error.TlsUnexpectedMessage;
        self.install_receive(application.client);
    }

    fn derive_handshake(
        self: *Connection,
        shared: [key_exchange.shared_bytes]u8,
        server_hello: []const u8,
    ) !void {
        self.transcript.update(server_hello);
        self.secrets = crypto.handshake(shared, self.hash());
        const local = if (self.role == .client) self.secrets.client else self.secrets.server;
        const remote = if (self.role == .client) self.secrets.server else self.secrets.client;
        if (self.leftover.len != 0) return error.TlsUnexpectedMessage;
        self.send = .init(local);
        self.receive = .init(remote);
        self.send_protected = true;
        self.receive_protected = true;
    }

    fn receive_peer_credentials(
        self: *Connection,
        message: wire.Message,
        trust: PeerTrust,
        comptime from_server: bool,
    ) !void {
        if (message.kind != mutual_wire.kind_certificate) return error.TlsUnexpectedMessage;
        try self.verify_peer_chain(message.body, trust);
        self.transcript.update(message.encoded);
        const verify = try self.expect_message(mutual_wire.kind_certificate_verify);
        const signature = try wire.parse_certificate_verify(verify.body);
        const signed = mutual_wire.signed_content(from_server, self.hash());
        signatures.verify(.{
            .algorithm = try wire.signature_algorithm(signature.algorithm, self.peer_key),
            .key = self.peer_key,
            .message = &signed,
            .signature = signature.signature,
        }) catch return error.CertificateSignatureInvalid;
        self.transcript.update(verify.encoded);
    }

    fn verify_peer_chain(self: *Connection, body: []const u8, trust: PeerTrust) !void {
        const certificates = try wire.parse_certificate(
            body,
            &self.workspace.certificates,
            &self.workspace.spans,
        );
        const verified = try chain.verify(.{
            .chain = certificates,
            .roots = trust.roots,
            .hostname = "",
            .now_sec = try self.current_time(),
            .hostname_required = false,
            .server_purpose_required = false,
        }, &self.workspace.verification);
        try peer_identity.match_torrent_name(
            &self.workspace.verification.certificates[0],
            trust.expected_name,
        );
        self.peer_key = verified.public_key;
    }

    fn current_time(self: *const Connection) !u64 {
        if (self.now_sec) |value| return value;
        const now = Io.Clock.real.now(self.io).toSeconds();
        if (now < 0) return error.InvalidCertificateTime;
        return @intCast(now);
    }

    fn receive_finished(self: *Connection, secret: crypto.Secret) !void {
        const message = try self.expect_message(mutual_wire.kind_finished);
        const actual = try wire.parse_finished(message.body);
        const expected = crypto.finished(secret, self.hash());
        if (!std.crypto.timing_safe.eql([32]u8, actual, expected)) return error.TlsFinishedInvalid;
        self.transcript.update(message.encoded);
    }

    fn send_credentials(
        self: *Connection,
        identity: ?*const peer_identity.Identity,
        comptime from_server: bool,
    ) !void {
        var list: [peer_identity.chain_len_max][]const u8 = undefined;
        const certificates: []const []const u8 = if (identity) |value|
            value.certificates(&list)
        else
            &.{};
        try self.send_handshake(try mutual_wire.certificate(certificates, &self.workspace.message));
        const local = identity orelse return;
        const content = mutual_wire.signed_content(from_server, self.hash());
        var signature: [peer_identity.signature_bytes_max]u8 = undefined;
        var noise: [peer_identity.noise_bytes]u8 = undefined;
        self.io.random(&noise);
        const signed = try local.sign(&content, noise, &signature);
        const encoded = try mutual_wire.certificate_verify(
            local.scheme(),
            signed,
            &self.workspace.message,
        );
        try self.send_handshake(encoded);
    }

    fn send_finished(self: *Connection, secret: crypto.Secret) !void {
        var buffer: [36]u8 = undefined;
        const encoded = try wire.encode_finished(crypto.finished(secret, self.hash()), &buffer);
        try self.send_handshake(encoded);
    }

    fn install_send(self: *Connection, secret: crypto.Secret) void {
        self.send_secret = secret;
        self.send = .init(secret);
    }

    fn install_receive(self: *Connection, secret: crypto.Secret) void {
        self.receive_secret = secret;
        self.receive = .init(secret);
        self.workspace.messages.release();
    }

    fn hash(self: *const Connection) [32]u8 {
        var copy = self.transcript;
        return copy.finalResult();
    }

    fn send_handshake(self: *Connection, message: []const u8) !void {
        self.transcript.update(message);
        var offset: usize = 0;
        while (offset < message.len) {
            const count = @min(message.len - offset, record.plaintext_bytes_max);
            const fragment = message[offset..][0..count];
            if (self.send_protected) {
                const packet = try self.send.seal(22, fragment, &self.workspace.outgoing);
                try self.write_all(packet);
            } else try self.send_plain(22, fragment);
            offset += count;
        }
    }

    fn send_plain(self: *Connection, kind: u8, bytes: []const u8) !void {
        if (bytes.len > record.plaintext_bytes_max) return error.TlsInvalidRecord;
        const output = &self.workspace.outgoing;
        output[0..3].* = .{ kind, 3, if (kind == 22 and self.role == .client) 1 else 3 };
        std.mem.writeInt(u16, output[3..5], @intCast(bytes.len), .big);
        @memcpy(output[5..][0..bytes.len], bytes);
        try self.write_all(output[0 .. 5 + bytes.len]);
    }

    fn send_alert(self: *Connection, code: u8) void {
        if (self.state == .closed) return;
        const body = [_]u8{ 2, code };
        if (self.send_protected) {
            const packet = self.send.seal(21, &body, &self.workspace.outgoing) catch return;
            self.write_all(packet) catch {};
        } else self.send_plain(21, &body) catch {};
    }

    fn expect_message(self: *Connection, kind: u8) !wire.Message {
        const message = try self.next_message();
        if (message.kind != kind) return error.TlsUnexpectedMessage;
        return message;
    }

    fn next_message(self: *Connection) !wire.Message {
        if (self.workspace.messages.ready) self.workspace.messages.release();
        while (true) {
            if (self.leftover.len != 0) {
                const fed = try self.workspace.messages.feed(self.leftover);
                self.leftover = self.leftover[fed.consumed..];
                if (fed.message) |message| return message;
                continue;
            }
            if (self.records >= handshake_records_max and self.state == .handshake) {
                return error.TlsRecordLimit;
            }
            const inner = try self.read_inner();
            if (inner.kind == 21) return error.TlsPeerAlert;
            if (inner.kind != 22 or inner.bytes.len == 0) return error.TlsUnexpectedMessage;
            self.leftover = inner.bytes;
        }
    }

    fn read_inner(self: *Connection) !record.Inner {
        while (true) {
            const packet = try self.read_record();
            if (packet[0] == 20) {
                if (self.state != .handshake or self.changes == 2 or packet.len != 6 or
                    packet[5] != 1) return error.TlsUnexpectedMessage;
                self.changes += 1;
                continue;
            }
            if (!self.receive_protected) {
                return .{ .kind = packet[0], .bytes = packet[5..] };
            }
            return self.receive.open(packet, &self.workspace.plaintext);
        }
    }

    fn read_record(self: *Connection) ![]const u8 {
        const header = self.workspace.incoming[0..5];
        try self.read_exact(header);
        if (header[1] != 3 or (header[2] != 3 and header[2] != 1)) return error.TlsInvalidRecord;
        const length = std.mem.readInt(u16, header[3..5], .big);
        if (length > record.ciphertext_bytes_max or length == 0) return error.TlsInvalidRecord;
        if (!self.receive_protected and length > record.plaintext_bytes_max) {
            return error.TlsInvalidRecord;
        }
        if (self.receive_protected and header[0] == 21) return error.TlsPeerAlert;
        if (self.receive_protected and header[0] != 23 and header[0] != 20) {
            return error.TlsUnexpectedMessage;
        }
        self.records +|= 1;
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
            } }, self.timeout);
            const count = (try result.net_read).data_len;
            if (count == 0) return error.TlsConnectionTruncated;
            offset += count;
        }
    }

    fn write_all(self: *Connection, bytes: []const u8) !void {
        var offset: usize = 0;
        while (offset < bytes.len) {
            const result = try self.io.operateTimeout(.{ .net_write = .{
                .socket_handle = self.stream.socket.handle,
                .data = &.{bytes[offset..]},
                .header = &.{},
            } }, self.timeout);
            const count = try result.net_write;
            if (count == 0) return error.EndOfStream;
            offset += count;
        }
    }

    pub fn write(self: *Connection, bytes: []const u8) !void {
        try self.expect_sendable();
        if (self.key_update_requested.swap(false, .acq_rel)) try self.send_key_update();
        var offset: usize = 0;
        while (offset < bytes.len) {
            const count = @min(bytes.len - offset, record.plaintext_bytes_max);
            const fragment = bytes[offset..][0..count];
            const packet = try self.send.seal(23, fragment, &self.workspace.outgoing);
            try self.write_all(packet);
            offset += count;
        }
    }

    pub fn read(self: *Connection, output: []u8) !usize {
        if (self.state != .ready) return error.TlsUnexpectedMessage;
        if (output.len == 0) return 0;
        while (self.pending_offset == self.pending_len) {
            if (self.close_received.load(.acquire)) return 0;
            const inner = try self.read_inner();
            switch (inner.kind) {
                21 => {
                    if (inner.bytes.len != 2 or inner.bytes[1] != 0) return error.TlsPeerAlert;
                    self.close_received.store(true, .release);
                    return 0;
                },
                22 => try self.post_handshake(inner.bytes),
                23 => {
                    if (self.workspace.messages.length != 0) return error.TlsUnexpectedMessage;
                    self.pending_offset = 0;
                    self.pending_len = inner.bytes.len;
                },
                else => return error.TlsUnexpectedMessage,
            }
        }
        const count = @min(output.len, self.pending_len - self.pending_offset);
        @memcpy(output[0..count], self.workspace.plaintext[self.pending_offset..][0..count]);
        self.pending_offset += count;
        return count;
    }

    pub fn read_exact_plain(self: *Connection, output: []u8) !void {
        var offset: usize = 0;
        while (offset < output.len) {
            const count = try self.read(output[offset..]);
            if (count == 0) return error.EndOfStream;
            offset += count;
        }
    }

    fn post_handshake(self: *Connection, bytes: []const u8) !void {
        var offset: usize = 0;
        while (offset < bytes.len) {
            const fed = try self.workspace.messages.feed(bytes[offset..]);
            offset += fed.consumed;
            const message = fed.message orelse continue;
            defer self.workspace.messages.release();
            if (self.post_messages == post_handshake_messages_max) {
                return error.TlsUnexpectedMessage;
            }
            self.post_messages += 1;
            switch (message.kind) {
                4 => if (self.role != .client) return error.TlsUnexpectedMessage,
                24 => {
                    if (offset != bytes.len) return error.TlsUnexpectedMessage;
                    try self.key_update(message.body);
                },
                else => return error.TlsUnexpectedMessage,
            }
        }
    }

    fn key_update(self: *Connection, body: []const u8) !void {
        if (body.len != 1 or body[0] > 1 or self.key_updates == key_updates_max) {
            return error.TlsUnexpectedMessage;
        }
        self.key_updates += 1;
        self.post_messages -= 1;
        self.receive_secret = crypto.update(self.receive_secret);
        self.receive = .init(self.receive_secret);
        if (body[0] == 1) self.key_update_requested.store(true, .release);
    }

    fn expect_sendable(self: *const Connection) !void {
        if (self.state != .ready or self.send_closed or self.close_received.load(.acquire)) {
            return error.TlsUnexpectedMessage;
        }
    }

    fn send_key_update(self: *Connection) !void {
        const packet = try self.send.seal(22, &.{ 24, 0, 0, 1, 0 }, &self.workspace.outgoing);
        try self.write_all(packet);
        self.send_secret = crypto.update(self.send_secret);
        self.send = .init(self.send_secret);
    }

    pub fn shutdown(self: *Connection) !void {
        if (self.state != .ready or self.send_closed) return error.TlsUnexpectedMessage;
        self.send_closed = true;
        const packet = try self.send.seal(21, &.{ 1, 0 }, &self.workspace.outgoing);
        try self.write_all(packet);
    }

    fn clear(self: *Connection) void {
        std.crypto.secureZero(u8, std.mem.asBytes(&self.secrets));
        self.send.clear();
        self.receive.clear();
        std.crypto.secureZero(u8, &self.send_secret);
        std.crypto.secureZero(u8, &self.receive_secret);
        std.crypto.secureZero(u8, &self.workspace.plaintext);
        self.state = .closed;
    }

    pub fn close(self: *Connection) void {
        self.clear();
        self.stream.close(self.io);
    }
};

fn digest_name(name: ?[]const u8) [32]u8 {
    var hasher = Sha256.init(.{});
    if (name) |value| {
        hasher.update(&.{1});
        hasher.update(value);
    }
    return hasher.finalResult();
}

fn alert_for(failure: anyerror) u8 {
    return switch (failure) {
        error.TlsUnknownServerName => 112,
        error.TlsCertificateRequired, error.CertificateChainEmpty => 116,
        error.CertificateUntrusted, error.CertificateIssuerMismatch => 48,
        error.CertificateExpired, error.CertificateNotYetValid => 45,
        error.CertificateSignatureInvalid, error.TlsFinishedInvalid => 51,
        error.CertificateTorrentNameMismatch => 42,
        error.TlsUnsupportedNegotiation, error.TlsRetryUnsupported => 40,
        error.TlsUnsupportedVersion => 70,
        error.TlsUnexpectedMessage => 10,
        error.TlsInvalidHandshake, error.TlsInvalidRecord => 50,
        error.TlsInvalidKeyShare => 47,
        error.TlsAuthenticationFailed => 20,
        else => 80,
    };
}

const tcp_listener = @import("../net/tcp_listener.zig");
const tcp = @import("../net/tcp_deadline.zig");

fn test_timeout() Io.Timeout {
    return .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(5) } };
}

const TestKeys = struct { send: crypto.Secret, receive: crypto.Secret };

fn ready_for_test(
    stream: Io.net.Stream,
    role: Role,
    workspace: *Workspace,
    keys: TestKeys,
) Connection {
    var result = Connection.init(testing_io, stream, role, test_timeout(), workspace);
    result.install_send(keys.send);
    result.install_receive(keys.receive);
    result.send_protected = true;
    result.receive_protected = true;
    result.state = .ready;
    return result;
}

fn send_key_update_request(connection: *Connection) !void {
    const request = [_]u8{ 24, 0, 0, 1, 1 };
    const packet = try connection.send.seal(22, &request, &connection.workspace.outgoing);
    try connection.write_all(packet);
    connection.send_secret = crypto.update(connection.send_secret);
    connection.send = .init(connection.send_secret);
}

test "mutual TLS: a requested key update is sealed by the writer, never by the reader" {
    const io = testing_io;
    const workspaces = try std.testing.allocator.alloc(Workspace, 2);
    defer std.testing.allocator.free(workspaces);
    var server = try tcp_listener.listen(io, .{ .address = .{ .ip4 = .loopback(0) } });
    defer server.deinit(io);
    const outgoing = try tcp.connect(io, server.socket.address, test_timeout());
    const incoming = try tcp.accept(io, &server, test_timeout());
    const left_secret: crypto.Secret = @splat(1);
    const right_secret: crypto.Secret = @splat(2);
    var left = ready_for_test(outgoing, .client, &workspaces[0], .{
        .send = left_secret,
        .receive = right_secret,
    });
    defer left.close();
    var right = ready_for_test(incoming, .server, &workspaces[1], .{
        .send = right_secret,
        .receive = left_secret,
    });
    defer right.close();
    try send_key_update_request(&right);
    try right.write("ping");
    var buffer: [8]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 4), try left.read(&buffer));
    try std.testing.expectEqualStrings("ping", buffer[0..4]);
    try std.testing.expectEqualSlices(u8, &left_secret, &left.send_secret);
    try left.write("pong");
    try std.testing.expectEqualSlices(u8, &crypto.update(left_secret), &left.send_secret);
    try std.testing.expectEqual(@as(usize, 4), try right.read(&buffer));
    try std.testing.expectEqualStrings("pong", buffer[0..4]);
    try std.testing.expectEqualSlices(u8, &left.send_secret, &right.receive_secret);
    try left.shutdown();
    try std.testing.expectError(error.TlsUnexpectedMessage, left.write("late"));
    try right.write("tail");
    try std.testing.expectEqual(@as(usize, 4), try left.read(&buffer));
}

test {
    _ = key_exchange;
}
