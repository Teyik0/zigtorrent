const std = @import("std");
const keys = @import("keys.zig");
const record = @import("record.zig");
const fragments = @import("fragments.zig");
const flights = @import("flight.zig");
const handshake = @import("handshake.zig");
const exchange = @import("exchange.zig");
const identity = @import("identity.zig");

pub const mtu_bytes_max = 1200;
pub const State = enum {
    server_hello,
    certificate,
    key_exchange,
    request_or_done,
    hello_done,
    server_finished,
    connected,
    closing,
    closed,
    failed,
};
pub const Workspace = struct {
    reassembly: fragments.Workspace,
    flight: flights.Workspace,
    decrypted: [record.plaintext_bytes_max]u8,
    fragment: [mtu_bytes_max]u8,
};
pub const Options = struct {
    identity: *const identity.Identity,
    trusted_peer: identity.Fingerprint,
    random: [32]u8,
    ephemeral_seed: [32]u8,
    now_ms: u64,
    timeout_ms: u32 = 30000,
    mtu_bytes: u16 = mtu_bytes_max,
};
pub const Feed = struct { consumed: u32, application: ?[]const u8 = null };

pub const Client = struct {
    workspace: *Workspace,
    local_identity: *const identity.Identity,
    trusted_peer: identity.Fingerprint,
    ephemeral: exchange.Ephemeral,
    reassembler: fragments.Reassembler,
    flight: flights.Flight,
    transcript: fragments.Transcript = .{},
    client_random: [32]u8,
    server_random: [32]u8 = @splat(0),
    signing_key: [65]u8 = @splat(0),
    shared: [32]u8 = @splat(0),
    master: keys.Master = @splat(0),
    sender: ?record.Sender = null,
    receiver: ?record.Receiver = null,
    group: handshake.Group = .x25519,
    state: State = .server_hello,
    failure: ?anyerror = null,
    deadline_ms: u64,
    last_ms: u64,
    plain_sequence: u64 = 0,
    send_sequence: u32 = 0,
    received_records: u32 = 0,
    cookie_count: u8 = 0,
    mtu_bytes: u16,
    certificate_requested: bool = false,
    received_ccs: bool = false,
    borrowed: bool = false,

    pub fn init(workspace: *Workspace, options: Options) !Client {
        _ = try options.identity.certificate_bytes();
        if (options.timeout_ms == 0 or options.timeout_ms > flights.timeout_ms_max or
            options.now_ms > std.math.maxInt(u64) - flights.timeout_ms_max * 2)
            return error.DtlsInvalidDeadline;
        if (options.mtu_bytes < 512 or options.mtu_bytes > mtu_bytes_max)
            return error.DtlsInvalidMtu;
        var result: Client = .{
            .workspace = workspace,
            .local_identity = options.identity,
            .trusted_peer = options.trusted_peer,
            .ephemeral = try exchange.Ephemeral.init(options.ephemeral_seed),
            .client_random = options.random,
            .deadline_ms = options.now_ms + options.timeout_ms,
            .last_ms = options.now_ms,
            .mtu_bytes = options.mtu_bytes,
            .reassembler = fragments.Reassembler.init(&workspace.reassembly, 0),
            .flight = flights.Flight.init(&workspace.flight),
        };
        errdefer result.cancel();
        try result.prepare_hello("", options.now_ms);
        return result;
    }

    fn prepare_hello(self: *Client, cookie: []const u8, now_ms: u64) !void {
        self.flight = flights.Flight.init(&self.workspace.flight);
        const body = try handshake.client_hello(.{
            .random = self.client_random,
            .cookie = cookie,
        }, &self.workspace.fragment);
        try self.append_message(1, body, .plaintext);
        try self.flight.begin(.{ .now_ms = now_ms, .deadline_ms = self.deadline_ms });
    }

    fn append_message(
        self: *Client,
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

    pub fn poll(self: *Client, now_ms: u64, output: []u8) !?[]const u8 {
        try self.advance(now_ms);
        try self.check_output(output);
        if (self.state == .connected) return null;
        if (output.len < self.mtu_bytes) return error.BufferTooSmall;
        if (self.state == .closing) {
            const bytes = try self.sender.?.seal(21, "\x01\x00", output);
            self.stop(.closed, null);
            return bytes;
        }
        if (self.plain_sequence >= record.records_per_key_max)
            return self.fail(error.DtlsSequenceExhausted);
        const capacity = self.mtu_bytes - record.header_bytes - record.expansion_bytes;
        const next = self.flight.poll(now_ms, self.workspace.fragment[0..capacity]) catch |err|
            return self.fail(err);
        const action = next orelse return null;
        if (action.protection == .encrypted)
            return try self.sender.?.seal(action.kind, action.bytes, output);
        const bytes = try record.plaintext(.{
            .kind = action.kind,
            .epoch = 0,
            .sequence = @intCast(self.plain_sequence),
        }, action.bytes, output);
        self.plain_sequence += 1;
        return bytes;
    }

    pub fn receive(self: *Client, input: struct { bytes: []const u8, now_ms: u64 }) !Feed {
        try self.advance(input.now_ms);
        if (self.borrowed) return error.InputBusy;
        if (input.bytes.len > 65507) return error.DtlsDatagramTooLarge;
        if (keys.overlap(input.bytes, std.mem.asBytes(self)) or
            keys.overlap(input.bytes, std.mem.asBytes(self.workspace)) or
            keys.overlap(input.bytes, std.mem.asBytes(self.local_identity)))
            return error.DtlsAliasedBuffer;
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

    fn reject(self: *Client, err: anyerror) anyerror {
        if (!discardable(err)) return self.fail(err);
        if (self.reassembler.borrowed) self.reassembler.discard();
        return err;
    }

    fn receive_plain(self: *Client, parsed: record.Parsed, now_ms: u64) !void {
        if (self.state == .connected or self.state == .closing) return;
        switch (parsed.header.kind) {
            22 => try self.receive_handshake(parsed.payload, false, now_ms),
            20 => {
                if (!std.mem.eql(u8, parsed.payload, "\x01")) return error.DtlsInvalidCcs;
                if (self.state == .server_finished and self.receiver != null)
                    self.received_ccs = true;
            },
            21 => {
                if (self.receiver == null) return error.DtlsPeerAlert;
            },
            else => {},
        }
    }

    fn receive_encrypted(self: *Client, opened: record.Opened, now_ms: u64) !?[]const u8 {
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

    fn receive_handshake(self: *Client, bytes: []const u8, encrypted: bool, now_ms: u64) !void {
        var offset: usize = 0;
        var count: usize = 0;
        while (offset < bytes.len) {
            if (count == 32) return error.DtlsHandshakeMessageLimit;
            const fragment = try fragments.parse(bytes[offset..]);
            if ((fragment.kind == 20) != encrypted) return error.DtlsUnexpectedProtection;
            const fed = try self.reassembler.feed(bytes[offset..]);
            offset += fed.consumed;
            count += 1;
            if (fed.disposition == .old and self.state != .connected)
                _ = try self.flight.peer_retransmitted(now_ms);
            while (try self.reassembler.peek()) |message| {
                try self.handle_message(message, now_ms);
                try self.reassembler.release();
            }
        }
    }

    fn handle_message(self: *Client, message: fragments.Message, now_ms: u64) !void {
        if (self.state == .server_hello and message.kind == 3) {
            if (self.cookie_count == 4) return error.DtlsCookieLimit;
            const cookie = try handshake.hello_verify(message.body);
            self.cookie_count += 1;
            self.transcript = .{};
            try self.prepare_hello(cookie, now_ms);
            return;
        }
        switch (self.state) {
            .server_hello => {
                if (message.kind != 2) return error.DtlsUnexpectedHandshake;
                self.server_random = try handshake.server_hello(message.body);
                self.state = .certificate;
            },
            .certificate => {
                if (message.kind != 11) return error.DtlsUnexpectedHandshake;
                self.signing_key = try handshake.peer_certificate(message.body, self.trusted_peer);
                self.state = .key_exchange;
            },
            .key_exchange => try self.accept_exchange(message),
            .request_or_done => {
                if (message.kind != 13) return error.DtlsClientAuthenticationRequired;
                try handshake.certificate_request(message.body);
                self.certificate_requested = true;
                self.state = .hello_done;
            },
            .hello_done => {
                if (message.kind != 14 or message.body.len != 0)
                    return error.DtlsUnexpectedHandshake;
                try self.transcript.add(message);
                try self.prepare_finished(now_ms);
                return;
            },
            .server_finished => {
                try self.accept_finished(message);
                return;
            },
            else => return error.DtlsUnexpectedHandshake,
        }
        try self.transcript.add(message);
    }

    fn accept_exchange(self: *Client, message: fragments.Message) !void {
        if (message.kind != 12) return error.DtlsUnexpectedHandshake;
        const peer = try handshake.server_key_exchange(message.body, .{
            .client_random = self.client_random,
            .server_random = self.server_random,
            .signing_key = self.signing_key,
        });
        self.shared = try self.ephemeral.shared(peer);
        self.group = peer.group;
        self.state = .request_or_done;
    }

    fn prepare_finished(self: *Client, now_ms: u64) !void {
        self.flight = flights.Flight.init(&self.workspace.flight);
        const body = try handshake.local_certificate(
            try self.local_identity.certificate_bytes(),
            &self.workspace.fragment,
        );
        try self.append_message(11, body, .plaintext);
        const public = try self.ephemeral.public(self.group);
        self.workspace.fragment[0] = @intCast(public.len);
        @memcpy(self.workspace.fragment[1..][0..public.len], public);
        try self.append_message(16, self.workspace.fragment[0 .. public.len + 1], .plaintext);
        self.master = keys.extended_master(.{
            .shared = self.shared,
            .session_hash = self.transcript.digest(),
        });
        const traffic = keys.material(self.master, .{
            .client = self.client_random,
            .server = self.server_random,
        });
        self.sender = try record.Sender.init(traffic.client, 1);
        self.receiver = try record.Receiver.init(traffic.server, 1);
        try self.append_signature();
        try self.flight.append_change_cipher_spec();
        const finished = keys.finished(self.master, .client, self.transcript.digest());
        try self.append_message(20, &finished, .encrypted);
        try self.flight.begin(.{ .now_ms = now_ms, .deadline_ms = self.deadline_ms });
        self.ephemeral.clear();
        std.crypto.secureZero(u8, &self.shared);
        self.state = .server_finished;
    }

    fn append_signature(self: *Client) !void {
        const output = &self.workspace.fragment;
        const signature = try self.local_identity.sign_hash(self.transcript.digest(), output[4..]);
        std.mem.writeInt(u16, output[0..2], handshake.signature_scheme, .big);
        std.mem.writeInt(u16, output[2..4], @intCast(signature.len), .big);
        try self.append_message(15, output[0 .. signature.len + 4], .plaintext);
    }

    fn accept_finished(self: *Client, message: fragments.Message) !void {
        if (message.kind != 20 or message.body.len != 12 or !self.received_ccs or
            self.flight.state != .waiting) return error.DtlsUnexpectedHandshake;
        const expected = keys.finished(self.master, .server, self.transcript.digest());
        if (!std.crypto.timing_safe.eql([12]u8, expected, message.body[0..12].*))
            return error.DtlsFinishedMismatch;
        try self.transcript.add(message);
        std.crypto.secureZero(u8, &self.master);
        self.flight.cancel(error.DtlsClosed);
        self.state = .connected;
    }

    pub fn write_application(self: *Client, input: struct {
        bytes: []const u8,
        now_ms: u64,
    }, output: []u8) ![]const u8 {
        try self.advance(input.now_ms);
        if (self.state != .connected) return error.DtlsNotConnected;
        try self.check_output(output);
        if (keys.overlap(input.bytes, std.mem.asBytes(self)) or
            keys.overlap(input.bytes, std.mem.asBytes(self.local_identity)))
            return error.DtlsAliasedBuffer;
        const maximum = self.mtu_bytes - record.header_bytes - record.expansion_bytes;
        if (input.bytes.len > maximum) return error.DtlsDatagramTooLarge;
        return self.sender.?.seal(23, input.bytes, output);
    }

    pub fn release(self: *Client) !void {
        if (!self.borrowed) return error.DtlsNoBorrow;
        self.borrowed = false;
    }

    pub fn close(self: *Client, now_ms: u64, output: []u8) ![]const u8 {
        try self.advance(now_ms);
        if (self.state != .connected) return error.DtlsNotConnected;
        try self.check_output(output);
        const bytes = try self.sender.?.seal(21, "\x01\x00", output);
        self.stop(.closed, null);
        return bytes;
    }

    pub fn tick(self: *Client, now_ms: u64) !void {
        try self.advance(now_ms);
    }

    fn advance(self: *Client, now_ms: u64) !void {
        if (self.failure) |failure| return failure;
        if (self.state == .closed) return error.DtlsClosed;
        if (now_ms < self.last_ms) return error.ClockWentBackwards;
        if (self.state != .connected and self.state != .closing and now_ms >= self.deadline_ms)
            return self.fail(error.DtlsHandshakeTimeout);
        self.last_ms = now_ms;
    }

    fn check_output(self: *const Client, output: []const u8) !void {
        if (keys.overlap(output, std.mem.asBytes(self)) or
            keys.overlap(output, std.mem.asBytes(self.workspace)) or
            keys.overlap(output, std.mem.asBytes(self.local_identity)))
            return error.DtlsAliasedBuffer;
    }

    fn fail(self: *Client, failure: anyerror) anyerror {
        self.stop(.failed, failure);
        return failure;
    }

    fn stop(self: *Client, state: State, failure: ?anyerror) void {
        self.state = state;
        if (self.failure == null) self.failure = failure;
        self.ephemeral.clear();
        if (self.sender) |*sender| sender.clear();
        if (self.receiver) |*receiver| receiver.clear();
        std.crypto.secureZero(u8, &self.master);
        std.crypto.secureZero(u8, &self.shared);
        self.reassembler.clear();
        self.flight.cancel(failure orelse error.DtlsClosed);
        std.crypto.secureZero(u8, &self.workspace.decrypted);
        self.borrowed = false;
    }

    pub fn cancel(self: *Client) void {
        self.stop(.closed, error.DtlsCanceled);
    }
};

pub fn discardable(err: anyerror) bool {
    return switch (err) {
        error.DtlsTruncatedHandshake,
        error.DtlsUnsupportedHandshake,
        error.DtlsHandshakeTooLarge,
        error.DtlsInvalidFragment,
        error.DtlsEmptyFragment,
        error.DtlsConflictingFragment,
        error.DtlsUnexpectedProtection,
        error.DtlsHandshakeMessageLimit,
        error.DtlsInvalidCcs,
        error.DtlsPeerAlert,
        error.DtlsCookieLimit,
        error.DtlsInvalidCookie,
        error.DtlsUnexpectedHandshake,
        error.DtlsInvalidHandshake,
        error.DtlsClientAuthenticationRequired,
        error.DtlsCertificateRequired,
        error.DtlsUnsupportedVersion,
        error.DtlsUnsupportedNegotiation,
        error.DtlsDuplicateExtension,
        error.DtlsExtensionLimit,
        error.DtlsUnsupportedExtension,
        error.DtlsExtendedMasterSecretRequired,
        error.DtlsRenegotiationUnsupported,
        error.DtlsUnsupportedAlpn,
        error.DtlsUnsupportedGroup,
        error.DtlsUnsupportedSignature,
        error.DtlsInvalidKeyShare,
        => true,
        else => false,
    };
}

const PhaseFixture = struct {
    workspace: *Workspace,
    identity: identity.Identity,
    client: Client,
    peer_sender: record.Sender,
    fragment: [128]u8 = undefined,
    wire: [1200]u8 = undefined,
    output: [1200]u8 = undefined,

    fn init(self: *PhaseFixture) !void {
        self.workspace = try std.testing.allocator.create(Workspace);
        errdefer std.testing.allocator.destroy(self.workspace);
        self.identity = try identity.Identity.init(.{
            .private_seed = @splat(1),
            .now_sec = 1793741712,
        });
        errdefer self.identity.clear();
        self.client = try Client.init(self.workspace, .{
            .identity = &self.identity,
            .trusted_peer = self.identity.fingerprint,
            .random = @splat(2),
            .ephemeral_seed = @splat(3),
            .now_ms = 0,
        });
        self.client.master = @splat(7);
        const traffic = keys.material(self.client.master, .{
            .client = self.client.client_random,
            .server = self.client.server_random,
        });
        self.client.receiver = try record.Receiver.init(traffic.server, 1);
        self.client.sender = try record.Sender.init(traffic.client, 1);
        self.peer_sender = try record.Sender.init(traffic.server, 1);
        self.client.state = .server_finished;
        self.client.received_ccs = true;
        self.client.flight.state = .waiting;
    }

    fn deinit(self: *PhaseFixture) void {
        self.client.cancel();
        self.peer_sender.clear();
        self.identity.clear();
        std.testing.allocator.destroy(self.workspace);
    }

    fn finish(self: *PhaseFixture, corrupt: bool) !Feed {
        var body = keys.finished(self.client.master, .server, self.client.transcript.digest());
        if (corrupt) body[0] ^= 1;
        const fragment = try fragments.encode(.{
            .kind = 20,
            .sequence = 0,
            .total_bytes = 12,
            .offset_bytes = 0,
            .body = &body,
        }, &self.fragment);
        const encrypted = try self.peer_sender.seal(22, fragment, &self.wire);
        return self.client.receive(.{ .bytes = encrypted, .now_ms = 0 });
    }
};

test "DTLS client: authenticated wrong Finished fails closed and erases traffic secrets" {
    var fixture: PhaseFixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try std.testing.expectError(error.DtlsFinishedMismatch, fixture.finish(true));
    try std.testing.expectEqual(State.failed, fixture.client.state);
    try std.testing.expect(std.mem.allEqual(u8, &fixture.client.master, 0));
    try std.testing.expect(fixture.client.sender.?.closed);
    try std.testing.expect(fixture.client.receiver.?.closed);
    try std.testing.expectError(error.DtlsFinishedMismatch, fixture.client.write_application(.{
        .bytes = "must not escape",
        .now_ms = 0,
    }, &fixture.output));
}

test "DTLS client: exhausted receive key fails while forged records stay discardable" {
    var fixture: PhaseFixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    var forged = try record.Sender.init(.{ .key = @splat(9), .iv = @splat(9) }, 1);
    const unauthenticated = try forged.seal(23, "forged", &fixture.wire);
    try std.testing.expectError(
        error.DtlsAuthenticationFailed,
        fixture.client.receive(.{ .bytes = unauthenticated, .now_ms = 0 }),
    );
    try std.testing.expect(fixture.client.failure == null);
    fixture.client.receiver.?.accepted = record.records_per_key_max;
    const packet = try fixture.peer_sender.seal(23, "exhausted", &fixture.wire);
    try std.testing.expectError(
        error.DtlsSequenceExhausted,
        fixture.client.receive(.{ .bytes = packet, .now_ms = 0 }),
    );
    try std.testing.expectEqual(State.failed, fixture.client.state);
    const failure = fixture.client.failure;
    try std.testing.expectEqual(@as(?anyerror, error.DtlsSequenceExhausted), failure);
}

test "DTLS client: verified Finished gates borrowed data echo and reciprocal encrypted close" {
    var fixture: PhaseFixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const premature = try fixture.peer_sender.seal(23, "premature", &fixture.wire);
    const withheld = try fixture.client.receive(.{ .bytes = premature, .now_ms = 0 });
    try std.testing.expect(withheld.application == null);
    try std.testing.expectEqual(State.server_finished, fixture.client.state);
    _ = try fixture.finish(false);
    try std.testing.expectEqual(State.connected, fixture.client.state);
    const packet = try fixture.peer_sender.seal(23, "verified", &fixture.wire);
    const fed = try fixture.client.receive(.{ .bytes = packet, .now_ms = 0 });
    try std.testing.expectEqualStrings("verified", fed.application.?);
    try std.testing.expectError(
        error.InputBusy,
        fixture.client.receive(.{ .bytes = packet, .now_ms = 0 }),
    );
    const echo = try fixture.client.write_application(.{
        .bytes = fed.application.?,
        .now_ms = 0,
    }, &fixture.output);
    try std.testing.expectEqual(@as(u8, 23), (try record.parse(echo)).header.kind);
    try fixture.client.release();
    const close = try fixture.peer_sender.seal(21, "\x01\x00", &fixture.wire);
    _ = try fixture.client.receive(.{ .bytes = close, .now_ms = 0 });
    try std.testing.expectEqual(State.closing, fixture.client.state);
    const response = (try fixture.client.poll(0, &fixture.output)).?;
    try std.testing.expectEqual(@as(u8, 21), (try record.parse(response)).header.kind);
    try std.testing.expectEqual(State.closed, fixture.client.state);
}

test "DTLS client: output capacity timeout and cancel cannot admit application bytes" {
    var fixture: PhaseFixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    fixture.client.cancel();
    fixture.client = try Client.init(fixture.workspace, .{
        .identity = &fixture.identity,
        .trusted_peer = fixture.identity.fingerprint,
        .random = @splat(2),
        .ephemeral_seed = @splat(3),
        .now_ms = 0,
    });
    @memset(&fixture.output, 0xa5);
    try std.testing.expectError(error.DtlsNotConnected, fixture.client.write_application(.{
        .bytes = "must not escape",
        .now_ms = 0,
    }, &fixture.output));
    try std.testing.expectError(
        error.BufferTooSmall,
        fixture.client.poll(0, fixture.output[0..32]),
    );
    try std.testing.expectEqual(@as(u8, 0), fixture.client.flight.cursor);
    try std.testing.expect(std.mem.allEqual(u8, &fixture.output, 0xa5));
    const hello = (try fixture.client.poll(0, &fixture.output)).?;
    for (0..hello.len) |length| {
        if (fixture.client.receive(.{ .bytes = hello[0..length], .now_ms = 0 })) |_|
            return error.TestExpectedError
        else |_| {}
    }
    try std.testing.expect(fixture.client.failure == null);
    try std.testing.expectError(
        error.DtlsHandshakeTimeout,
        fixture.client.poll(30000, &fixture.output),
    );
    try std.testing.expectError(
        error.DtlsHandshakeTimeout,
        fixture.client.poll(0, &fixture.output),
    );
    try std.testing.expect(std.mem.allEqual(u8, &fixture.client.ephemeral.x_secret, 0));
    fixture.client.cancel();
    try std.testing.expectError(
        error.DtlsHandshakeTimeout,
        fixture.client.poll(0, &fixture.output),
    );
}
