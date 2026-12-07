const std = @import("std");
const client = @import("client.zig");
const keys = @import("keys.zig");
const record = @import("record.zig");
const fragments = @import("fragments.zig");
const flights = @import("flight.zig");
const handshake = @import("handshake.zig");
const codec = @import("server_handshake.zig");
const exchange = @import("exchange.zig");
const identity = @import("identity.zig");

pub const Workspace = client.Workspace;
pub const Feed = client.Feed;
pub const State = enum {
    client_hello,
    certificate,
    key_exchange,
    certificate_verify,
    client_finished,
    server_finished,
    connected,
    closing,
    closed,
    failed,
};
pub const Options = struct {
    dtls: client.Options,
    cookie_key: [32]u8,
    endpoint_binding: [32]u8,
};

pub const Server = struct {
    workspace: *Workspace,
    local_identity: *const identity.Identity,
    trusted_peer: identity.Fingerprint,
    ephemeral: exchange.Ephemeral,
    reassembler: fragments.Reassembler,
    flight: flights.Flight,
    transcript: fragments.Transcript = .{},
    client_random: [32]u8 = @splat(0),
    server_random: [32]u8,
    signing_key: [65]u8 = @splat(0),
    master: keys.Master = @splat(0),
    cookie_key: [32]u8,
    endpoint_binding: [32]u8,
    sender: ?record.Sender = null,
    receiver: ?record.Receiver = null,
    group: handshake.Group = .x25519,
    state: State = .client_hello,
    failure: ?anyerror = null,
    deadline_ms: u64,
    last_ms: u64,
    plain_sequence: u64 = 0,
    hello_record_sequence: u48 = 0,
    send_sequence: u32 = 0,
    received_records: u32 = 0,
    cookie_count: u8 = 0,
    mtu_bytes: u16,
    received_ccs: bool = false,
    borrowed: bool = false,

    pub fn init(workspace: *Workspace, options: Options) !Server {
        const dtls = options.dtls;
        _ = try dtls.identity.certificate_bytes();
        if (dtls.timeout_ms == 0 or dtls.timeout_ms > flights.timeout_ms_max or
            dtls.now_ms > std.math.maxInt(u64) - @as(u64, dtls.timeout_ms) - 240000)
            return error.DtlsInvalidDeadline;
        if (dtls.mtu_bytes < 512 or dtls.mtu_bytes > client.mtu_bytes_max)
            return error.DtlsInvalidMtu;
        return .{
            .workspace = workspace,
            .local_identity = dtls.identity,
            .trusted_peer = dtls.trusted_peer,
            .ephemeral = try exchange.Ephemeral.init(dtls.ephemeral_seed),
            .server_random = dtls.random,
            .cookie_key = options.cookie_key,
            .endpoint_binding = options.endpoint_binding,
            .deadline_ms = dtls.now_ms + dtls.timeout_ms,
            .last_ms = dtls.now_ms,
            .mtu_bytes = dtls.mtu_bytes,
            .reassembler = fragments.Reassembler.init(&workspace.reassembly, 0),
            .flight = flights.Flight.init(&workspace.flight),
        };
    }

    pub fn poll(self: *Server, now_ms: u64, output: []u8) !?[]const u8 {
        try self.advance(now_ms);
        try self.check_output(output);
        if (output.len < self.mtu_bytes) return error.BufferTooSmall;
        if (self.state == .closing) {
            const bytes = try self.sender.?.seal(21, "\x01\x00", output);
            self.stop(.closed, null);
            return bytes;
        }
        if (self.flight.state == .preparing or self.flight.state == .closed) return null;
        if (self.state == .client_hello) self.plain_sequence = self.hello_record_sequence;
        if (self.plain_sequence >= record.records_per_key_max)
            return self.fail(error.DtlsSequenceExhausted);
        const capacity = self.mtu_bytes - record.header_bytes - record.expansion_bytes;
        const next = self.flight.poll(now_ms, self.workspace.fragment[0..capacity]) catch |err|
            return self.fail(err);
        const action = next orelse return null;
        const bytes = if (action.protection == .encrypted)
            try self.sender.?.seal(action.kind, action.bytes, output)
        else blk: {
            const result = try record.plaintext(.{
                .kind = action.kind,
                .epoch = 0,
                .sequence = @intCast(self.plain_sequence),
            }, action.bytes, output);
            if (self.state != .client_hello) self.plain_sequence += 1;
            break :blk result;
        };
        if (self.state == .server_finished and self.flight.state == .waiting) {
            try self.flight.retain_finished(now_ms);
            self.state = .connected;
        }
        return bytes;
    }

    pub fn receive(self: *Server, input: struct { bytes: []const u8, now_ms: u64 }) !Feed {
        try self.advance(input.now_ms);
        if (self.borrowed) return error.InputBusy;
        if (input.bytes.len > 65507) return error.DtlsDatagramTooLarge;
        try self.check_output(input.bytes);
        const parsed = try record.parse(input.bytes);
        self.received_records +|= 1;
        var result: Feed = .{ .consumed = parsed.consumed };
        if (parsed.header.epoch == 0) {
            self.receive_plain(parsed, input.now_ms) catch |err| return self.reject(err);
        } else if (parsed.header.epoch == 1 and self.received_ccs and self.receiver != null) {
            const opened = self.receiver.?.open(parsed.bytes, &self.workspace.decrypted) catch |err|
                return if (err == error.DtlsSequenceExhausted) self.fail(err) else err;
            result.application = self.receive_encrypted(opened, input.now_ms) catch |err|
                return self.fail(err);
        }
        return result;
    }

    fn reject(self: *Server, err: anyerror) anyerror {
        if (!client.discardable(err)) return self.fail(err);
        if (self.reassembler.borrowed) self.reassembler.discard();
        return err;
    }

    fn receive_plain(self: *Server, parsed: record.Parsed, now_ms: u64) !void {
        if (self.state == .connected or self.state == .closing) return;
        switch (parsed.header.kind) {
            22 => {
                if (self.state == .client_hello)
                    self.hello_record_sequence = parsed.header.sequence;
                try self.receive_handshake(parsed.payload, false, now_ms);
            },
            20 => {
                if (!std.mem.eql(u8, parsed.payload, "\x01")) return error.DtlsInvalidCcs;
                if (self.state == .client_finished and self.receiver != null)
                    self.received_ccs = true;
            },
            21 => if (self.receiver == null) return error.DtlsPeerAlert,
            else => {},
        }
    }

    fn receive_encrypted(self: *Server, opened: record.Opened, now_ms: u64) !?[]const u8 {
        switch (opened.header.kind) {
            22 => try self.receive_handshake(opened.bytes, true, now_ms),
            23 => if (self.state == .connected) {
                self.borrowed = true;
                return opened.bytes;
            },
            21 => {
                if (opened.bytes.len != 2 or opened.bytes[0] < 1 or opened.bytes[0] > 2)
                    return error.DtlsInvalidAlert;
                if (opened.bytes[0] == 1 and opened.bytes[1] == 0) {
                    if (self.state != .connected) return error.DtlsClosedDuringHandshake;
                    self.state = .closing;
                } else return error.DtlsPeerAlert;
            },
            else => return error.DtlsUnexpectedRecord,
        }
        return null;
    }

    fn receive_handshake(self: *Server, bytes: []const u8, encrypted: bool, now_ms: u64) !void {
        var offset: usize = 0;
        var count: usize = 0;
        while (offset < bytes.len) {
            if (count == 32) return error.DtlsHandshakeMessageLimit;
            const fragment = try fragments.parse(bytes[offset..]);
            if ((fragment.kind == 20) != encrypted) return error.DtlsUnexpectedProtection;
            const fed = try self.reassembler.feed(bytes[offset..]);
            offset += fed.consumed;
            count += 1;
            if (fed.disposition == .old and self.flight.state != .preparing and
                self.flight.state != .closed) _ = try self.flight.peer_retransmitted(now_ms);
            while (try self.reassembler.peek()) |message| {
                try self.handle_message(message, now_ms);
                try self.reassembler.release();
            }
        }
    }

    fn handle_message(self: *Server, message: fragments.Message, now_ms: u64) !void {
        switch (self.state) {
            .client_hello => return self.accept_hello(message, now_ms),
            .certificate => {
                if (message.kind != 11) return error.DtlsCertificateRequired;
                self.signing_key = try handshake.peer_certificate(message.body, self.trusted_peer);
                self.state = .key_exchange;
            },
            .key_exchange => return self.accept_exchange(message),
            .certificate_verify => {
                if (message.kind != 15) return error.DtlsClientAuthenticationRequired;
                try codec.certificate_verify(message.body, .{
                    .hash = self.transcript.digest(),
                    .public_key = self.signing_key,
                });
                self.state = .client_finished;
            },
            .client_finished => return self.accept_finished(message, now_ms),
            else => return error.DtlsUnexpectedHandshake,
        }
        try self.transcript.add(message);
    }

    fn cookie(self: *const Server, hello: codec.Hello) [32]u8 {
        var result: [32]u8 = undefined;
        var hmac = std.crypto.auth.hmac.sha2.HmacSha256.init(&self.cookie_key);
        hmac.update(&self.endpoint_binding);
        hmac.update(&hello.parameters_hash);
        hmac.final(&result);
        return result;
    }

    fn accept_hello(self: *Server, message: fragments.Message, now_ms: u64) !void {
        if (message.kind != 1) return error.DtlsUnexpectedHandshake;
        const hello = try codec.client_hello(message.body);
        const expected = self.cookie(hello);
        self.plain_sequence = self.hello_record_sequence;
        if (hello.cookie.len != 32 or
            !std.crypto.timing_safe.eql([32]u8, expected, hello.cookie[0..32].*))
        {
            if (self.cookie_count == 4) return error.DtlsCookieLimit;
            self.cookie_count += 1;
            self.flight = flights.Flight.init(&self.workspace.flight);
            const body = try codec.hello_verify(expected, &self.workspace.fragment);
            try self.flight.append(.{
                .message = .{ .kind = 3, .sequence = @intCast(self.send_sequence), .body = body },
                .protection = .plaintext,
            });
            self.send_sequence += 1;
            try self.flight.begin(.{ .now_ms = now_ms, .deadline_ms = self.deadline_ms });
            return;
        }
        self.client_random = hello.random;
        self.group = hello.group;
        self.transcript = .{};
        try self.transcript.add(message);
        try self.prepare_hello(hello, now_ms);
        std.crypto.secureZero(u8, &self.cookie_key);
        self.state = .certificate;
    }

    fn append_message(
        self: *Server,
        kind: u8,
        body: []const u8,
        protection: flights.Protection,
    ) !void {
        if (self.send_sequence == 64) return error.DtlsHandshakeSequenceLimit;
        const message: fragments.Message = .{
            .kind = kind,
            .sequence = @intCast(self.send_sequence),
            .body = body,
        };
        try self.flight.append(.{ .message = message, .protection = protection });
        try self.transcript.add(message);
        self.send_sequence += 1;
    }

    fn prepare_hello(self: *Server, hello: codec.Hello, now_ms: u64) !void {
        self.flight = flights.Flight.init(&self.workspace.flight);
        const output = &self.workspace.fragment;
        try self.append_message(2, try codec.server_hello(.{
            .random = self.server_random,
            .hello = hello,
        }, output), .plaintext);
        try self.append_message(11, try handshake.local_certificate(
            try self.local_identity.certificate_bytes(),
            output,
        ), .plaintext);
        try self.append_message(12, try codec.server_key_exchange(.{
            .client_random = self.client_random,
            .server_random = self.server_random,
            .group = self.group,
            .public_key = try self.ephemeral.public(self.group),
            .signer = self.local_identity,
        }, output), .plaintext);
        try self.append_message(13, "\x01\x40\x00\x02\x04\x03\x00\x00", .plaintext);
        try self.append_message(14, "", .plaintext);
        try self.flight.begin(.{ .now_ms = now_ms, .deadline_ms = self.deadline_ms });
    }

    fn accept_exchange(self: *Server, message: fragments.Message) !void {
        if (message.kind != 16) return error.DtlsUnexpectedHandshake;
        var reader: handshake.Reader = .{ .bytes = message.body };
        const public = try reader.vector(u8);
        try reader.finish();
        var shared = try self.ephemeral.shared(.{ .group = self.group, .public_key = public });
        defer std.crypto.secureZero(u8, &shared);
        try self.transcript.add(message);
        self.master = keys.extended_master(.{
            .shared = shared,
            .session_hash = self.transcript.digest(),
        });
        const traffic = keys.material(self.master, .{
            .client = self.client_random,
            .server = self.server_random,
        });
        self.sender = try record.Sender.init(traffic.server, 1);
        self.receiver = try record.Receiver.init(traffic.client, 1);
        self.ephemeral.clear();
        self.state = .certificate_verify;
    }

    fn accept_finished(self: *Server, message: fragments.Message, now_ms: u64) !void {
        if (message.kind != 20 or message.body.len != 12 or !self.received_ccs or
            self.flight.state != .waiting) return error.DtlsUnexpectedHandshake;
        const expected = keys.finished(self.master, .client, self.transcript.digest());
        if (!std.crypto.timing_safe.eql([12]u8, expected, message.body[0..12].*))
            return error.DtlsFinishedMismatch;
        try self.transcript.add(message);
        self.flight = flights.Flight.init(&self.workspace.flight);
        try self.flight.append_change_cipher_spec();
        const finished = keys.finished(self.master, .server, self.transcript.digest());
        try self.append_message(20, &finished, .encrypted);
        std.crypto.secureZero(u8, &self.master);
        try self.flight.begin(.{
            .now_ms = now_ms,
            .deadline_ms = self.deadline_ms,
        });
        self.state = .server_finished;
    }

    pub fn write_application(self: *Server, input: struct {
        bytes: []const u8,
        now_ms: u64,
    }, output: []u8) ![]const u8 {
        try self.advance(input.now_ms);
        if (self.state != .connected) return error.DtlsNotConnected;
        try self.check_output(output);
        if (keys.overlap(input.bytes, std.mem.asBytes(self)) or
            keys.overlap(input.bytes, std.mem.asBytes(self.local_identity)))
            return error.DtlsAliasedBuffer;
        if (input.bytes.len > self.mtu_bytes - record.header_bytes - record.expansion_bytes)
            return error.DtlsDatagramTooLarge;
        return self.sender.?.seal(23, input.bytes, output);
    }

    pub fn release(self: *Server) !void {
        if (!self.borrowed) return error.DtlsNoBorrow;
        self.borrowed = false;
    }

    pub fn close(self: *Server, now_ms: u64, output: []u8) ![]const u8 {
        try self.advance(now_ms);
        if (self.state != .connected) return error.DtlsNotConnected;
        try self.check_output(output);
        const bytes = try self.sender.?.seal(21, "\x01\x00", output);
        self.stop(.closed, null);
        return bytes;
    }

    pub fn tick(self: *Server, now_ms: u64) !void {
        try self.advance(now_ms);
    }

    fn advance(self: *Server, now_ms: u64) !void {
        if (self.failure) |failure| return failure;
        if (self.state == .closed) return error.DtlsClosed;
        if (now_ms < self.last_ms) return error.ClockWentBackwards;
        if (self.state != .connected and self.state != .closing and now_ms >= self.deadline_ms)
            return self.fail(error.DtlsHandshakeTimeout);
        if (self.state == .connected and now_ms >= self.flight.deadline_ms)
            self.flight.cancel(error.DtlsClosed);
        self.last_ms = now_ms;
    }

    fn check_output(self: *const Server, output: []const u8) !void {
        if (keys.overlap(output, std.mem.asBytes(self)) or
            keys.overlap(output, std.mem.asBytes(self.workspace)) or
            keys.overlap(output, std.mem.asBytes(self.local_identity)))
            return error.DtlsAliasedBuffer;
    }

    fn fail(self: *Server, failure: anyerror) anyerror {
        self.stop(.failed, failure);
        return failure;
    }

    fn stop(self: *Server, state: State, failure: ?anyerror) void {
        self.state = state;
        if (self.failure == null) self.failure = failure;
        self.ephemeral.clear();
        if (self.sender) |*sender| sender.clear();
        if (self.receiver) |*receiver| receiver.clear();
        std.crypto.secureZero(u8, &self.master);
        std.crypto.secureZero(u8, &self.cookie_key);
        self.reassembler.clear();
        self.flight.cancel(failure orelse error.DtlsClosed);
        std.crypto.secureZero(u8, &self.workspace.decrypted);
        self.borrowed = false;
    }

    pub fn cancel(self: *Server) void {
        self.stop(.closed, error.DtlsCanceled);
    }
};

const Fixture = struct {
    client_workspace: *Workspace,
    server_workspace: *Workspace,
    client_identity: identity.Identity,
    server_identity: identity.Identity,
    initiator: client.Client,
    responder: Server,
    bytes: [1200]u8 = undefined,
    now_ms: u64 = 0,
    loss: enum { none, verify, finished } = .none,
    dropped: bool = false,

    fn init(self: *Fixture) !void {
        self.client_workspace = try std.testing.allocator.create(Workspace);
        errdefer std.testing.allocator.destroy(self.client_workspace);
        self.server_workspace = try std.testing.allocator.create(Workspace);
        errdefer std.testing.allocator.destroy(self.server_workspace);
        self.client_identity = try identity.Identity.init(.{
            .private_seed = @splat(1),
            .now_sec = 1793741712,
        });
        errdefer self.client_identity.clear();
        self.server_identity = try identity.Identity.init(.{
            .private_seed = @splat(2),
            .now_sec = 1793741712,
        });
        errdefer self.server_identity.clear();
        self.initiator = try client.Client.init(self.client_workspace, .{
            .identity = &self.client_identity,
            .trusted_peer = self.server_identity.fingerprint,
            .random = @splat(3),
            .ephemeral_seed = @splat(4),
            .now_ms = 0,
        });
        errdefer self.initiator.cancel();
        self.responder = try Server.init(self.server_workspace, .{
            .dtls = .{
                .identity = &self.server_identity,
                .trusted_peer = self.client_identity.fingerprint,
                .random = @splat(5),
                .ephemeral_seed = @splat(6),
                .now_ms = 0,
            },
            .cookie_key = @splat(7),
            .endpoint_binding = @splat(8),
        });
        self.now_ms = 0;
        self.loss = .none;
        self.dropped = false;
    }

    fn deinit(self: *Fixture) void {
        self.initiator.cancel();
        self.responder.cancel();
        self.client_identity.clear();
        self.server_identity.clear();
        std.testing.allocator.destroy(self.client_workspace);
        std.testing.allocator.destroy(self.server_workspace);
    }

    fn connect(self: *Fixture) !void {
        for (0..1000) |_| {
            for (0..16) |_| {
                const bytes = try self.initiator.poll(self.now_ms, &self.bytes) orelse break;
                _ = try self.responder.receive(.{ .bytes = bytes, .now_ms = self.now_ms });
            }
            for (0..16) |_| {
                const bytes = try self.responder.poll(self.now_ms, &self.bytes) orelse break;
                const parsed = try record.parse(bytes);
                const verify = self.loss == .verify and parsed.header.epoch == 0 and
                    parsed.header.kind == 22 and parsed.payload[0] == 3;
                const finished = self.loss == .finished and parsed.header.epoch == 1 and
                    parsed.header.kind == 22;
                if (!self.dropped and (verify or finished)) {
                    self.dropped = true;
                    continue;
                }
                _ = try self.initiator.receive(.{ .bytes = bytes, .now_ms = self.now_ms });
            }
            if (self.initiator.state == .connected and self.responder.state == .connected) return;
            self.now_ms += 25;
        }
        return error.TestDtlsNotConnected;
    }
};

test "DTLS server: mutually authenticated cookie exchange delivers encrypted duplex and close" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try fixture.connect();
    try std.testing.expectEqual(@as(u8, 1), fixture.responder.cookie_count);
    try std.testing.expect(std.mem.allEqual(u8, &fixture.responder.cookie_key, 0));
    try std.testing.expect(std.mem.allEqual(u8, &fixture.responder.master, 0));
    try std.testing.expect(std.mem.allEqual(u8, &fixture.responder.ephemeral.x_secret, 0));
    const request = try fixture.initiator.write_application(.{
        .bytes = "from client",
        .now_ms = fixture.now_ms,
    }, &fixture.bytes);
    const received = try fixture.responder.receive(.{ .bytes = request, .now_ms = fixture.now_ms });
    try std.testing.expectEqualStrings("from client", received.application.?);
    try std.testing.expectError(error.InputBusy, fixture.responder.receive(.{
        .bytes = request,
        .now_ms = fixture.now_ms,
    }));
    try fixture.responder.release();
    try std.testing.expectEqual(flights.State.waiting, fixture.responder.flight.state);
    try std.testing.expect(fixture.responder.flight.finished_retained);
    const reply = try fixture.responder.write_application(.{
        .bytes = "from server",
        .now_ms = fixture.now_ms,
    }, &fixture.bytes);
    const fed = try fixture.initiator.receive(.{ .bytes = reply, .now_ms = fixture.now_ms });
    try std.testing.expectEqualStrings("from server", fed.application.?);
    try fixture.initiator.release();
    const closing = try fixture.responder.close(fixture.now_ms, &fixture.bytes);
    _ = try fixture.initiator.receive(.{ .bytes = closing, .now_ms = fixture.now_ms });
    _ = (try fixture.initiator.poll(fixture.now_ms, &fixture.bytes)).?;
    try std.testing.expectEqual(client.State.closed, fixture.initiator.state);
    try std.testing.expectEqual(State.closed, fixture.responder.state);
    try std.testing.expect(std.mem.allEqual(u8, &fixture.responder.sender.?.material.key, 0));
}

test "DTLS server: lost cookie and server Finished retransmit without transcript changes" {
    for ([_]@FieldType(Fixture, "loss"){ .verify, .finished }) |loss| {
        var fixture: Fixture = undefined;
        try fixture.init();
        defer fixture.deinit();
        fixture.loss = loss;
        try fixture.connect();
        try std.testing.expect(fixture.dropped);
        try std.testing.expect(fixture.now_ms >= 1000);
        if (loss == .finished) try std.testing.expect(fixture.responder.flight.retransmissions > 0);
    }
}

test "DTLS server: wrong fingerprint rejects before any application admission and clears keys" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    fixture.responder.trusted_peer.hash[0] ^= 1;
    try std.testing.expectError(error.DtlsFingerprintMismatch, fixture.connect());
    try std.testing.expectEqual(State.failed, fixture.responder.state);
    try std.testing.expect(std.mem.allEqual(u8, &fixture.responder.ephemeral.x_secret, 0));
    try std.testing.expect(std.mem.allEqual(u8, &fixture.responder.cookie_key, 0));
    try std.testing.expectError(
        error.DtlsFingerprintMismatch,
        fixture.responder.write_application(.{
            .bytes = "rejected",
            .now_ms = fixture.now_ms,
        }, &fixture.bytes),
    );
}

test "DTLS server: output backpressure aliases deadline and cancellation remain bounded" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try std.testing.expectError(
        error.BufferTooSmall,
        fixture.responder.poll(0, fixture.bytes[0..1]),
    );
    try std.testing.expectError(error.DtlsAliasedBuffer, fixture.responder.poll(
        0,
        std.mem.asBytes(&fixture.responder),
    ));
    try std.testing.expectEqual(
        @as(?[]const u8, null),
        try fixture.responder.poll(0, &fixture.bytes),
    );
    try std.testing.expectError(error.DtlsNotConnected, fixture.responder.write_application(.{
        .bytes = "not ready",
        .now_ms = 0,
    }, &fixture.bytes));
    try std.testing.expectError(error.DtlsHandshakeTimeout, fixture.responder.tick(30000));
    fixture.responder.cancel();
    try std.testing.expectError(error.DtlsHandshakeTimeout, fixture.responder.tick(30000));
    try std.testing.expect(std.mem.allEqual(u8, &fixture.responder.ephemeral.p_secret, 0));
}

const FuzzContext = struct { signer: *const identity.Identity, workspace: *Workspace };

test "DTLS server: hostile cookie and client flights erase keys and keep resources bounded fuzz" {
    var signer = try identity.Identity.init(.{ .private_seed = @splat(1), .now_sec = 1793741712 });
    defer signer.clear();
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const context: FuzzContext = .{ .signer = &signer, .workspace = workspace };
    try std.testing.fuzz(context, fuzz_server, .{});
}

fn fuzz_server(context: FuzzContext, smith: *std.testing.Smith) !void {
    var server = try Server.init(context.workspace, .{
        .dtls = .{
            .identity = context.signer,
            .trusted_peer = context.signer.fingerprint,
            .random = @splat(2),
            .ephemeral_seed = @splat(3),
            .now_ms = 0,
        },
        .cookie_key = @splat(4),
        .endpoint_binding = @splat(5),
    });
    defer server.cancel();
    var body: [512]u8 = undefined;
    var fragment: [1024]u8 = undefined;
    var wire: [1200]u8 = undefined;
    if (smith.value(bool)) try fuzz_cookie_exchange(&server, &body, &fragment, &wire);
    var now_ms: u64 = 0;
    for (0..32) |_| {
        now_ms += smith.index(2001);
        for (&body) |*byte| byte.* = smith.value(u8);
        const kinds = [_]u8{ 1, 11, 16, 15, 20 };
        const encoded = try fragments.encode(.{
            .kind = kinds[smith.index(kinds.len)],
            .sequence = @intCast(smith.index(8)),
            .total_bytes = @intCast(body.len),
            .offset_bytes = 0,
            .body = &body,
        }, &fragment);
        const message = try record.plaintext(.{
            .kind = 22,
            .epoch = 0,
            .sequence = @intCast(smith.index(100)),
        }, encoded, &wire);
        _ = server.receive(.{ .bytes = message, .now_ms = now_ms }) catch {};
        _ = server.poll(now_ms, &wire) catch {};
        try std.testing.expect(server.cookie_count <= 4 and server.send_sequence <= 64);
        if (server.failure != null) break;
    }
    const failure = server.failure;
    server.cancel();
    if (failure) |expected| try std.testing.expectEqual(expected, server.failure.?);
    try std.testing.expect(std.mem.allEqual(u8, &server.master, 0));
    try std.testing.expect(std.mem.allEqual(u8, &server.cookie_key, 0));
    try std.testing.expect(std.mem.allEqual(u8, &server.ephemeral.x_secret, 0));
    if (server.sender) |sender| {
        try std.testing.expect(std.mem.allEqual(u8, &sender.material.key, 0));
    }
}

fn fuzz_cookie_exchange(server: *Server, body: []u8, fragment: []u8, wire: []u8) !void {
    const first = try handshake.client_hello(.{ .random = @splat(9), .cookie = "" }, body);
    const hello = try codec.client_hello(first);
    const cookie_bytes = server.cookie(hello);
    for (0..2) |index| {
        const encoded = try handshake.client_hello(.{
            .random = @splat(9),
            .cookie = if (index == 0) "" else &cookie_bytes,
        }, body);
        const framed = try fragments.encode(.{
            .kind = 1,
            .sequence = @intCast(index),
            .total_bytes = @intCast(encoded.len),
            .offset_bytes = 0,
            .body = encoded,
        }, fragment);
        const message = try record.plaintext(.{
            .kind = 22,
            .epoch = 0,
            .sequence = @intCast(index),
        }, framed, wire);
        _ = try server.receive(.{ .bytes = message, .now_ms = 0 });
        for (0..16) |_| _ = try server.poll(0, wire) orelse break;
    }
}

test "DTLS server: final flight remains available for two MSL after application delivery" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try fixture.connect();
    const deadline_ms = fixture.responder.flight.deadline_ms;
    const packet = try fixture.initiator.write_application(.{
        .bytes = "confirmed",
        .now_ms = fixture.now_ms,
    }, &fixture.bytes);
    _ = try fixture.responder.receive(.{ .bytes = packet, .now_ms = fixture.now_ms });
    try fixture.responder.release();
    try std.testing.expectEqual(
        @as(?[]const u8, null),
        try fixture.responder.poll(180000, &fixture.bytes),
    );
    try std.testing.expect(try fixture.responder.flight.peer_retransmitted(180000));
    const ccs = (try fixture.responder.poll(180000, &fixture.bytes)).?;
    try std.testing.expectEqual(@as(u8, 20), (try record.parse(ccs)).header.kind);
    const finished = (try fixture.responder.poll(180000, &fixture.bytes)).?;
    try std.testing.expectEqual(@as(u16, 1), (try record.parse(finished)).header.epoch);
    try fixture.responder.tick(deadline_ms);
    try std.testing.expectEqual(flights.State.closed, fixture.responder.flight.state);
    try std.testing.expectEqual(State.connected, fixture.responder.state);
    _ = try fixture.responder.write_application(.{
        .bytes = "still connected",
        .now_ms = deadline_ms,
    }, &fixture.bytes);
}

test "DTLS server: repeated ClientHello echoes its record sequence and cookies bind endpoint" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const first = (try fixture.initiator.poll(0, &fixture.bytes)).?;
    var first_copy: [1200]u8 = undefined;
    @memcpy(first_copy[0..first.len], first);
    const parsed = try record.parse(first_copy[0..first.len]);
    const hello = try codec.client_hello((try fragments.parse(parsed.payload)).body);
    const cookie_before = fixture.responder.cookie(hello);
    fixture.responder.endpoint_binding[0] ^= 1;
    const cookie_changed = fixture.responder.cookie(hello);
    try std.testing.expect(!std.mem.eql(u8, &cookie_before, &cookie_changed));
    fixture.responder.endpoint_binding[0] ^= 1;
    _ = try fixture.responder.receive(.{ .bytes = first, .now_ms = 0 });
    _ = (try fixture.responder.poll(0, &fixture.bytes)).?;
    const repeated = try record.plaintext(.{
        .kind = 22,
        .epoch = 0,
        .sequence = 9,
    }, parsed.payload, &fixture.bytes);
    _ = try fixture.responder.receive(.{ .bytes = repeated, .now_ms = 1000 });
    const verify = (try fixture.responder.poll(1000, &fixture.bytes)).?;
    try std.testing.expectEqual(@as(u48, 9), (try record.parse(verify)).header.sequence);
    try std.testing.expectEqual(State.client_hello, fixture.responder.state);
    try std.testing.expect(fixture.responder.receiver == null);
}

test "DTLS server: invalid cookies have four bounded answers and never fail the server" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    var body: [512]u8 = undefined;
    var fragment: [1024]u8 = undefined;
    for (0..5) |index| {
        const hello = try handshake.client_hello(.{
            .random = @splat(9),
            .cookie = "invalid",
        }, &body);
        const framed = try fragments.encode(.{
            .kind = 1,
            .sequence = @intCast(index),
            .total_bytes = @intCast(hello.len),
            .offset_bytes = 0,
            .body = hello,
        }, &fragment);
        const message = try record.plaintext(.{
            .kind = 22,
            .epoch = 0,
            .sequence = @intCast(index),
        }, framed, &fixture.bytes);
        if (index == 4) {
            try std.testing.expectError(error.DtlsCookieLimit, fixture.responder.receive(.{
                .bytes = message,
                .now_ms = 0,
            }));
            try std.testing.expectEqual(null, try fixture.responder.poll(0, &fixture.bytes));
        } else {
            _ = try fixture.responder.receive(.{ .bytes = message, .now_ms = 0 });
            _ = (try fixture.responder.poll(0, &fixture.bytes)).?;
        }
    }
    try std.testing.expectEqual(@as(u8, 4), fixture.responder.cookie_count);
    try std.testing.expect(fixture.responder.failure == null);
    try std.testing.expectEqual(State.client_hello, fixture.responder.state);
}

test "DTLS server: the received record statistic saturates without failing the handshake" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    fixture.responder.received_records = std.math.maxInt(u32);
    try std.testing.expectError(error.DtlsTruncatedRecord, fixture.responder.receive(.{
        .bytes = "\x16",
        .now_ms = 0,
    }));
    try fixture.connect();
    try std.testing.expectEqual(std.math.maxInt(u32), fixture.responder.received_records);
}

fn inject_plain(target: anytype, kind: u8, payload: []const u8, sequence: u48) !void {
    var wire: [256]u8 = undefined;
    const bytes = try record.plaintext(.{
        .kind = kind,
        .epoch = 0,
        .sequence = sequence,
    }, payload, &wire);
    if (target.receive(.{ .bytes = bytes, .now_ms = 0 })) |_| {} else |err| {
        try std.testing.expect(client.discardable(err));
    }
    try std.testing.expect(target.failure == null);
}

test "DTLS endpoints: malformed unauthenticated records are discarded and setup completes" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    var fragment: [64]u8 = undefined;
    const done = try fragments.encode(.{
        .kind = 14,
        .sequence = 0,
        .total_bytes = 0,
        .offset_bytes = 0,
        .body = "",
    }, &fragment);
    for ([_]u48{ 40, 41 }) |sequence| {
        try inject_plain(&fixture.responder, 22, done, sequence);
        try inject_plain(&fixture.initiator, 22, done, sequence);
    }
    try inject_plain(&fixture.responder, 21, "\x02\x28", 42);
    try inject_plain(&fixture.initiator, 21, "\x02\x28", 42);
    try inject_plain(&fixture.responder, 22, done[0..5], 43);
    try inject_plain(&fixture.initiator, 20, "\x02", 43);
    try fixture.connect();
}

test "DTLS server: initialization reserves clock space for the complete retention interval" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try std.testing.expectError(error.DtlsInvalidDeadline, Server.init(fixture.server_workspace, .{
        .dtls = .{
            .identity = &fixture.server_identity,
            .trusted_peer = fixture.client_identity.fingerprint,
            .random = @splat(1),
            .ephemeral_seed = @splat(2),
            .now_ms = std.math.maxInt(u64) - 240000,
        },
        .cookie_key = @splat(3),
        .endpoint_binding = @splat(4),
    }));
}
