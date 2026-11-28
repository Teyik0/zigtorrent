const std = @import("std");
const ice_module = @import("../ice/agent.zig");
const dtls_module = @import("../dtls/connection.zig");
const dtls_client = @import("../dtls/client.zig");
const keys = @import("../dtls/keys.zig");

pub const Workspace = dtls_module.Workspace;
pub const Protocol = enum { stun, dtls };
pub const Datagram = struct {
    local_socket: u8,
    destination: std.Io.net.IpAddress,
    protocol: Protocol,
    bytes: []const u8,
    send_before_ms: ?u64 = null,
};
pub const Options = struct {
    ice: ice_module.Options,
    dtls: dtls_client.Options,
    dtls_role: keys.Side = .client,
    server_cookie_key: ?[32]u8 = null,
};
pub const Input = struct {
    local_socket: u8,
    from: std.Io.net.IpAddress,
    bytes: []const u8,
    now_ms: u64,
};
pub const Feed = dtls_module.Feed;

pub const Transport = struct {
    ice: ice_module.Agent,
    dtls: dtls_module.Connection,
    closed: bool = false,
    failure: ?anyerror = null,

    pub fn init(workspace: *Workspace, options: Options) !Transport {
        if (options.ice.now_ms != options.dtls.now_ms) return error.RtcClockMismatch;
        if (options.ice.connect_timeout_ms != options.dtls.timeout_ms)
            return error.RtcDeadlineMismatch;
        var agent = try ice_module.Agent.init(options.ice);
        errdefer agent.cancel();
        return .{
            .ice = agent,
            .dtls = try init_dtls(workspace, options),
        };
    }

    pub fn add_local(self: *Transport, candidate: ice_module.Candidate) !u8 {
        try self.check_open();
        return self.ice.add_local(candidate);
    }

    pub fn add_remote(self: *Transport, candidate: ice_module.Candidate) !u8 {
        try self.check_open();
        return self.ice.add_remote(candidate);
    }

    pub fn poll(self: *Transport, now_ms: u64, output: []u8) !?Datagram {
        try self.advance(now_ms);
        try self.check_buffer(output);
        if (try self.ice.poll(now_ms, output)) |action| return .{
            .local_socket = action.local_socket,
            .destination = action.destination,
            .protocol = .stun,
            .bytes = action.bytes,
        };
        const selected = self.ice.selected_pair(now_ms) orelse return null;
        const bytes = self.dtls.poll(now_ms, output) catch |err| {
            if (self.dtls.failure() != null) return self.fail(err);
            return err;
        };
        const payload = bytes orelse return null;
        const result = Datagram{
            .local_socket = selected.local_socket,
            .destination = selected.remote.address,
            .protocol = .dtls,
            .bytes = payload,
            .send_before_ms = selected.consent_ms + ice_module.types.consent_expiry_ms,
        };
        if (self.dtls.state() == .closed) self.stop(null);
        return result;
    }

    pub fn receive(self: *Transport, input: Input) !Feed {
        try self.advance(input.now_ms);
        try self.check_buffer(input.bytes);
        if (input.bytes.len == 0) return error.RtcEmptyDatagram;
        if (input.bytes.len > 65507) return error.RtcDatagramTooLarge;
        if (input.bytes[0] <= 3) {
            self.ice.receive(.{
                .local_socket = input.local_socket,
                .from = input.from,
                .bytes = input.bytes,
                .now_ms = input.now_ms,
            }) catch |err| {
                if (self.ice.failure != null) return self.fail(err);
                return err;
            };
            return .{ .consumed = @intCast(input.bytes.len) };
        }
        if (input.bytes[0] < 20 or input.bytes[0] > 63) return error.RtcUnsupportedDatagram;
        const selected = self.ice.selected_pair(input.now_ms) orelse return error.RtcIceNotReady;
        if (selected.local_socket != input.local_socket or
            !selected.remote.address.eql(&input.from)) return error.IceWrongSource;
        const fed = self.dtls.receive(.{
            .bytes = input.bytes,
            .now_ms = input.now_ms,
        }) catch |err| {
            if (self.dtls.failure() != null) return self.fail(err);
            return err;
        };
        return fed;
    }

    pub fn write_application(self: *Transport, input: struct {
        bytes: []const u8,
        now_ms: u64,
    }, output: []u8) !Datagram {
        try self.advance(input.now_ms);
        try self.check_buffer(output);
        if (keys.overlap(input.bytes, std.mem.asBytes(self)) or
            keys.overlap(input.bytes, std.mem.asBytes(self.dtls.identity())))
            return error.RtcAliasedBuffer;
        const selected = self.ice.selected_pair(input.now_ms) orelse return error.RtcIceNotReady;
        const bytes = try self.dtls.write_application(.{
            .bytes = input.bytes,
            .now_ms = input.now_ms,
        }, output);
        return .{
            .local_socket = selected.local_socket,
            .destination = selected.remote.address,
            .protocol = .dtls,
            .bytes = bytes,
            .send_before_ms = selected.consent_ms + ice_module.types.consent_expiry_ms,
        };
    }

    pub fn release(self: *Transport) !void {
        try self.check_open();
        try self.dtls.release();
    }

    pub fn close(self: *Transport, now_ms: u64, output: []u8) !Datagram {
        try self.advance(now_ms);
        try self.check_buffer(output);
        const selected = self.ice.selected_pair(now_ms) orelse return error.RtcIceNotReady;
        const bytes = try self.dtls.close(now_ms, output);
        self.stop(null);
        return .{
            .local_socket = selected.local_socket,
            .destination = selected.remote.address,
            .protocol = .dtls,
            .bytes = bytes,
            .send_before_ms = selected.consent_ms + ice_module.types.consent_expiry_ms,
        };
    }

    pub fn connected(self: *const Transport, now_ms: u64) bool {
        return !self.closed and self.ice.can_send(now_ms) and self.dtls.state() == .connected;
    }

    fn advance(self: *Transport, now_ms: u64) !void {
        try self.check_open();
        self.ice.tick(now_ms) catch |err| {
            if (self.ice.failure != null) return self.fail(err);
            return err;
        };
        self.dtls.tick(now_ms) catch |err| {
            if (self.dtls.failure() != null) return self.fail(err);
            return err;
        };
    }

    fn check_open(self: *const Transport) !void {
        if (self.failure) |failure| return failure;
        if (self.closed) return error.RtcClosed;
    }

    fn check_buffer(self: *const Transport, bytes: []const u8) !void {
        if (keys.overlap(bytes, std.mem.asBytes(self)) or
            keys.overlap(bytes, std.mem.asBytes(self.dtls.workspace())) or
            keys.overlap(bytes, std.mem.asBytes(self.dtls.identity())))
            return error.RtcAliasedBuffer;
    }

    fn fail(self: *Transport, failure: anyerror) anyerror {
        self.stop(failure);
        return self.failure.?;
    }

    fn stop(self: *Transport, failure: ?anyerror) void {
        if (self.closed) return;
        self.closed = true;
        self.failure = failure;
        self.ice.cancel();
        self.dtls.cancel();
    }

    pub fn cancel(self: *Transport) void {
        self.stop(error.RtcCanceled);
    }
};

fn init_dtls(workspace: *Workspace, options: Options) !dtls_module.Connection {
    if (options.dtls_role == .client) {
        if (options.server_cookie_key != null) return error.RtcUnexpectedServerCookie;
        return dtls_module.Connection.init(workspace, .{ .client = options.dtls });
    }
    return dtls_module.Connection.init(workspace, .{ .server = .{
        .dtls = options.dtls,
        .cookie_key = options.server_cookie_key orelse return error.RtcServerCookieRequired,
        .endpoint_binding = options.ice.seed,
    } });
}

const Fixture = struct {
    workspace: *Workspace,
    identity: @import("../dtls/identity.zig").Identity,
    transport: Transport,
    peer: ice_module.Agent,
    output: [2048]u8 = undefined,
    peer_output: [2048]u8 = undefined,
    now_ms: u64 = 0,

    fn init(self: *Fixture) !void {
        try self.init_role(.client);
    }

    fn init_role(self: *Fixture, role: keys.Side) !void {
        self.workspace = try std.testing.allocator.create(Workspace);
        errdefer std.testing.allocator.destroy(self.workspace);
        self.identity = try @import("../dtls/identity.zig").Identity.init(.{
            .private_seed = @splat(1),
            .now_sec = 1793741712,
        });
        errdefer self.identity.clear();
        const local = try ice_module.Credentials.init(.{
            .ufrag = "aaaa",
            .password = "aaaaaaaaaaaaaaaaaaaaaa",
        });
        const remote = try ice_module.Credentials.init(.{
            .ufrag = "bbbb",
            .password = "bbbbbbbbbbbbbbbbbbbbbb",
        });
        const options: ice_module.Options = .{
            .local = local,
            .remote = remote,
            .seed = @splat(2),
            .tiebreaker = 2,
            .role = .controlled,
            .now_ms = 0,
            .connect_timeout_ms = 60000,
        };
        self.transport = try Transport.init(self.workspace, .{
            .ice = options,
            .dtls_role = role,
            .server_cookie_key = if (role == .server) @as([32]u8, @splat(6)) else null,
            .dtls = .{
                .identity = &self.identity,
                .trusted_peer = self.identity.fingerprint,
                .random = @splat(3),
                .ephemeral_seed = @splat(4),
                .now_ms = 0,
                .timeout_ms = 60000,
            },
        });
        var peer_options = options;
        peer_options.local = remote;
        peer_options.remote = local;
        peer_options.role = .controlling;
        peer_options.tiebreaker = 3;
        peer_options.seed = @splat(5);
        self.peer = try ice_module.Agent.init(peer_options);
        _ = try self.transport.add_local(.{ .address = .{ .ip4 = .loopback(40001) } });
        _ = try self.peer.add_local(.{ .address = .{ .ip4 = .loopback(40002) } });
        _ = try self.peer.add_remote(.{ .address = .{ .ip4 = .loopback(40001) } });
        self.now_ms = 0;
    }

    fn deinit(self: *Fixture) void {
        self.transport.cancel();
        self.peer.cancel();
        self.identity.clear();
        std.testing.allocator.destroy(self.workspace);
    }

    fn connect_ice(self: *Fixture) !void {
        for (0..100) |_| {
            for (0..16) |_| {
                const datagram = try self.peer.poll(self.now_ms, &self.peer_output) orelse break;
                _ = try self.transport.receive(.{
                    .local_socket = 0,
                    .from = self.peer.locals[0].address,
                    .bytes = datagram.bytes,
                    .now_ms = self.now_ms,
                });
            }
            for (0..16) |_| {
                const datagram = try self.transport.poll(self.now_ms, &self.output) orelse break;
                if (datagram.protocol != .stun) continue;
                try self.peer.receive(.{
                    .local_socket = 0,
                    .from = self.transport.ice.locals[0].address,
                    .bytes = datagram.bytes,
                    .now_ms = self.now_ms,
                });
            }
            if (self.transport.ice.can_send(self.now_ms) and self.peer.can_send(self.now_ms))
                return;
            self.now_ms += 50;
        }
        return error.TestIceNotConnected;
    }
};

test "WebRTC transport: no DTLS emission or admission before nomination then selected socket only" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try std.testing.expect((try fixture.transport.poll(0, &fixture.output)) == null);
    try std.testing.expectEqual(@as(u64, 0), fixture.transport.dtls.client.plain_sequence);
    try std.testing.expectError(error.RtcIceNotReady, fixture.transport.receive(.{
        .local_socket = 0,
        .from = .{ .ip4 = .loopback(40002) },
        .bytes = "\x16\xfe\xfd",
        .now_ms = 0,
    }));
    try fixture.connect_ice();
    try std.testing.expect(!fixture.transport.connected(fixture.now_ms));
    try std.testing.expectError(error.DtlsNotConnected, fixture.transport.write_application(.{
        .bytes = "not admitted",
        .now_ms = fixture.now_ms,
    }, &fixture.output));
    const before = fixture.transport.dtls.client.received_records;
    try std.testing.expectError(error.IceWrongSource, fixture.transport.receive(.{
        .local_socket = 0,
        .from = .{ .ip4 = .loopback(40003) },
        .bytes = "\x16\xfe\xfd",
        .now_ms = fixture.now_ms,
    }));
    try std.testing.expectError(error.IceWrongSource, fixture.transport.receive(.{
        .local_socket = 1,
        .from = .{ .ip4 = .loopback(40002) },
        .bytes = "\x16\xfe\xfd",
        .now_ms = fixture.now_ms,
    }));
    try std.testing.expectEqual(before, fixture.transport.dtls.client.received_records);
}

test "WebRTC transport: consent expiry seals DTLS and cannot be revived by older time" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try fixture.connect_ice();
    const consent = fixture.transport.ice.selected_pair(fixture.now_ms).?.consent_ms;
    try std.testing.expectError(
        error.IceConsentExpired,
        fixture.transport.poll(consent + ice_module.types.consent_expiry_ms, &fixture.output),
    );
    try std.testing.expect(fixture.transport.closed);
    try std.testing.expect(
        std.mem.allEqual(u8, &fixture.transport.dtls.client.ephemeral.x_secret, 0),
    );
    try std.testing.expectError(
        error.IceConsentExpired,
        fixture.transport.poll(0, &fixture.output),
    );
}

test "WebRTC transport: capacity aliasing unsupported packets and cancellation fail explicitly" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try std.testing.expectError(
        error.RtcAliasedBuffer,
        fixture.transport.poll(0, std.mem.asBytes(&fixture.transport)),
    );
    try std.testing.expectError(error.RtcUnsupportedDatagram, fixture.transport.receive(.{
        .local_socket = 0,
        .from = .{ .ip4 = .loopback(40002) },
        .bytes = "rtp",
        .now_ms = 0,
    }));
    try fixture.connect_ice();
    try std.testing.expectError(
        error.BufferTooSmall,
        fixture.transport.poll(fixture.now_ms + 1000, fixture.output[0..32]),
    );
    try std.testing.expect(!fixture.transport.closed);
    _ = try fixture.transport.poll(fixture.now_ms + 1000, &fixture.output);
    fixture.transport.cancel();
    try std.testing.expectError(
        error.RtcCanceled,
        fixture.transport.poll(fixture.now_ms + 1000, &fixture.output),
    );
}

test "WebRTC transport: authenticated consent revocation erases established traffic keys" {
    const record = @import("../dtls/record.zig");
    const stun = @import("../stun/packet.zig");
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try fixture.connect_ice();
    const material: record.Material = .{ .key = @splat(9), .iv = @splat(8) };
    fixture.transport.dtls.client.sender = try record.Sender.init(material, 1);
    fixture.transport.dtls.client.receiver = try record.Receiver.init(material, 1);
    fixture.transport.dtls.client.state = .connected;
    const output = try fixture.transport.write_application(.{
        .bytes = "consented",
        .now_ms = fixture.now_ms,
    }, &fixture.output);
    try std.testing.expectEqual(Protocol.dtls, output.protocol);
    try std.testing.expectEqual(
        fixture.transport.ice.selected_pair(fixture.now_ms).?.consent_ms +
            ice_module.types.consent_expiry_ms,
        output.send_before_ms.?,
    );
    try std.testing.expectError(error.RtcAliasedBuffer, fixture.transport.write_application(.{
        .bytes = std.mem.asBytes(&fixture.transport.ice),
        .now_ms = fixture.now_ms,
    }, &fixture.output));
    try std.testing.expect(output.destination.eql(&fixture.peer.locals[0].address));
    const now = fixture.transport.ice.consent_at_ms;
    const request = (try fixture.transport.poll(now, &fixture.output)).?;
    try std.testing.expectEqual(Protocol.stun, request.protocol);
    const response = try stun.encode(.{
        .header = .{ .class = .failure, .transaction = request.bytes[8..20].* },
        .attributes = &.{.{ .kind = 9, .value = "\x00\x00\x04\x03Forbidden" }},
        .key = fixture.peer.options.local.password(),
    }, &fixture.peer_output);
    try std.testing.expectError(error.IceConsentRevoked, fixture.transport.receive(.{
        .local_socket = 0,
        .from = fixture.peer.locals[0].address,
        .bytes = response,
        .now_ms = now,
    }));
    try std.testing.expect(fixture.transport.closed);
    try std.testing.expect(
        std.mem.allEqual(u8, &fixture.transport.dtls.client.sender.?.material.key, 0),
    );
    try std.testing.expect(
        std.mem.allEqual(u8, &fixture.transport.dtls.client.receiver.?.material.key, 0),
    );
    try std.testing.expectError(error.IceConsentRevoked, fixture.transport.write_application(.{
        .bytes = "revoked",
        .now_ms = now,
    }, &fixture.output));
}

test "WebRTC server: nomination source and consent gate DTLS before any cookie processing" {
    var fixture: Fixture = undefined;
    try fixture.init_role(.server);
    defer fixture.deinit();
    try std.testing.expectEqual(dtls_module.State.connecting, fixture.transport.dtls.state());
    try std.testing.expectEqual(
        @as(?Datagram, null),
        try fixture.transport.poll(0, &fixture.output),
    );
    try std.testing.expectError(error.RtcIceNotReady, fixture.transport.receive(.{
        .local_socket = 0,
        .from = .{ .ip4 = .loopback(40002) },
        .bytes = "\x16\xfe\xfd",
        .now_ms = 0,
    }));
    try std.testing.expectEqual(@as(u32, 0), fixture.transport.dtls.server.received_records);
    try std.testing.expectEqualSlices(
        u8,
        &fixture.transport.ice.options.seed,
        &fixture.transport.dtls.server.endpoint_binding,
    );
    try fixture.connect_ice();
    try std.testing.expectError(error.IceWrongSource, fixture.transport.receive(.{
        .local_socket = 0,
        .from = .{ .ip4 = .loopback(40003) },
        .bytes = "\x16\xfe\xfd",
        .now_ms = fixture.now_ms,
    }));
    try std.testing.expectEqual(@as(u32, 0), fixture.transport.dtls.server.received_records);
    const consent = fixture.transport.ice.selected_pair(fixture.now_ms).?.consent_ms;
    try std.testing.expectError(error.IceConsentExpired, fixture.transport.poll(
        consent + ice_module.types.consent_expiry_ms,
        &fixture.output,
    ));
    try std.testing.expect(std.mem.allEqual(u8, &fixture.transport.dtls.server.cookie_key, 0));
    try std.testing.expect(
        std.mem.allEqual(u8, &fixture.transport.dtls.server.ephemeral.x_secret, 0),
    );
}

test "WebRTC server: traffic keys and loans stop on cancellation and wrapper aliases reject" {
    const record = @import("../dtls/record.zig");
    var fixture: Fixture = undefined;
    try fixture.init_role(.server);
    defer fixture.deinit();
    try fixture.connect_ice();
    const material: record.Material = .{ .key = @splat(9), .iv = @splat(8) };
    fixture.transport.dtls.server.sender = try record.Sender.init(material, 1);
    fixture.transport.dtls.server.receiver = try record.Receiver.init(material, 1);
    fixture.transport.dtls.server.state = .connected;
    fixture.transport.dtls.server.received_ccs = true;
    try std.testing.expect(fixture.transport.connected(fixture.now_ms));
    _ = try fixture.transport.write_application(.{
        .bytes = "server",
        .now_ms = fixture.now_ms,
    }, &fixture.output);
    try std.testing.expectError(error.DtlsAliasedBuffer, fixture.transport.dtls.receive(.{
        .bytes = std.mem.asBytes(&fixture.transport.dtls),
        .now_ms = fixture.now_ms,
    }));
    var peer = try record.Sender.init(material, 1);
    const inbound = try peer.seal(23, "borrowed", &fixture.peer_output);
    const fed = try fixture.transport.receive(.{
        .local_socket = 0,
        .from = .{ .ip4 = .loopback(40002) },
        .bytes = inbound,
        .now_ms = fixture.now_ms,
    });
    const loan = fed.application orelse return error.TestMissingApplication;
    try std.testing.expectEqualStrings("borrowed", loan);
    fixture.transport.cancel();
    try std.testing.expect(std.mem.allEqual(u8, loan, 0));
    try std.testing.expect(
        std.mem.allEqual(u8, &fixture.transport.dtls.server.sender.?.material.key, 0),
    );
    try std.testing.expect(
        std.mem.allEqual(u8, &fixture.transport.dtls.server.receiver.?.material.key, 0),
    );
    try std.testing.expectEqual(dtls_module.State.closed, fixture.transport.dtls.state());
    try std.testing.expectError(error.RtcCanceled, fixture.transport.release());
}

test "WebRTC server: server cookie entropy is mandatory and client configuration stays explicit" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const options: Options = .{
        .ice = fixture.transport.ice.options,
        .dtls = .{
            .identity = &fixture.identity,
            .trusted_peer = fixture.identity.fingerprint,
            .random = @splat(3),
            .ephemeral_seed = @splat(4),
            .now_ms = 0,
            .timeout_ms = 60000,
        },
        .dtls_role = .server,
    };
    try std.testing.expectError(
        error.RtcServerCookieRequired,
        Transport.init(fixture.workspace, options),
    );
    var invalid = options;
    invalid.dtls_role = .client;
    invalid.server_cookie_key = @splat(9);
    try std.testing.expectError(
        error.RtcUnexpectedServerCookie,
        Transport.init(fixture.workspace, invalid),
    );
}

test "WebRTC server: authenticated consent revocation erases established traffic and cookie keys" {
    const record = @import("../dtls/record.zig");
    const stun = @import("../stun/packet.zig");
    var fixture: Fixture = undefined;
    try fixture.init_role(.server);
    defer fixture.deinit();
    try fixture.connect_ice();
    const material: record.Material = .{ .key = @splat(9), .iv = @splat(8) };
    fixture.transport.dtls.server.sender = try record.Sender.init(material, 1);
    fixture.transport.dtls.server.receiver = try record.Receiver.init(material, 1);
    fixture.transport.dtls.server.state = .connected;
    const now_ms = fixture.transport.ice.consent_at_ms;
    const request = (try fixture.transport.poll(now_ms, &fixture.output)).?;
    try std.testing.expectEqual(Protocol.stun, request.protocol);
    const response = try stun.encode(.{
        .header = .{ .class = .failure, .transaction = request.bytes[8..20].* },
        .attributes = &.{.{ .kind = 9, .value = "\x00\x00\x04\x03Forbidden" }},
        .key = fixture.peer.options.local.password(),
    }, &fixture.peer_output);
    try std.testing.expectError(error.IceConsentRevoked, fixture.transport.receive(.{
        .local_socket = 0,
        .from = fixture.peer.locals[0].address,
        .bytes = response,
        .now_ms = now_ms,
    }));
    const server = &fixture.transport.dtls.server;
    try std.testing.expect(std.mem.allEqual(u8, &server.sender.?.material.key, 0));
    try std.testing.expect(std.mem.allEqual(u8, &server.receiver.?.material.key, 0));
    try std.testing.expect(std.mem.allEqual(u8, &server.cookie_key, 0));
    try std.testing.expectError(
        error.IceConsentRevoked,
        fixture.transport.poll(0, &fixture.output),
    );
    try std.testing.expectError(error.DtlsCanceled, fixture.transport.dtls.receive(.{
        .bytes = std.mem.asBytes(&fixture.transport.dtls),
        .now_ms = 0,
    }));
}

test "WebRTC transport: hostile packets preserve DTLS role and nominated-source bounds fuzz" {
    try std.testing.fuzz({}, fuzz_transport, .{});
}

fn fuzz_transport(_: void, smith: *std.testing.Smith) !void {
    var fixture: Fixture = undefined;
    try fixture.init_role(if (smith.value(bool)) .client else .server);
    defer fixture.deinit();
    if (smith.value(bool)) try fixture.connect_ice();
    var now_ms = fixture.now_ms;
    for (0..32) |_| {
        now_ms += smith.index(2001);
        const bytes = try fuzz_datagram(smith, &fixture.peer_output);
        const source: std.Io.net.IpAddress = .{
            .ip4 = .loopback(if (smith.value(bool)) 40002 else 40003),
        };
        _ = fixture.transport.receive(.{
            .local_socket = @intCast(smith.index(2)),
            .from = source,
            .bytes = bytes,
            .now_ms = now_ms,
        }) catch {};
        _ = fixture.transport.poll(now_ms, fixture.output[0..smith.index(2049)]) catch {};
        _ = fixture.transport.write_application(.{
            .bytes = "not admitted",
            .now_ms = now_ms,
        }, &fixture.output) catch {};
        if (fixture.transport.failure != null) break;
    }
    const failure_before = fixture.transport.failure;
    fixture.transport.cancel();
    if (failure_before) |expected|
        try std.testing.expectEqual(expected, fixture.transport.failure.?);
    try std.testing.expect(fixture.transport.closed);
    try std.testing.expectEqual(dtls_module.State.closed, fixture.transport.dtls.state());
    switch (fixture.transport.dtls) {
        inline else => |peer| {
            try std.testing.expect(std.mem.allEqual(u8, &peer.ephemeral.x_secret, 0));
            try std.testing.expect(std.mem.allEqual(u8, &peer.ephemeral.p_secret, 0));
            if (peer.sender) |sender|
                try std.testing.expect(std.mem.allEqual(u8, &sender.material.key, 0));
        },
    }
    switch (fixture.transport.dtls) {
        .server => |peer| try std.testing.expect(std.mem.allEqual(u8, &peer.cookie_key, 0)),
        .client => {},
    }
}

fn fuzz_datagram(smith: *std.testing.Smith, output: []u8) ![]const u8 {
    if (smith.value(bool)) {
        const length = smith.index(output.len + 1);
        for (output[0..length]) |*byte| byte.* = smith.value(u8);
        return output[0..length];
    }
    const handshake = @import("../dtls/handshake.zig");
    const fragments = @import("../dtls/fragments.zig");
    const record = @import("../dtls/record.zig");
    var body: [512]u8 = undefined;
    var fragment: [1024]u8 = undefined;
    const hello = try handshake.client_hello(.{
        .random = @splat(3),
        .cookie = if (smith.value(bool)) "bad" else "",
    }, &body);
    const bytes = try fragments.encode(.{
        .kind = 1,
        .sequence = @intCast(smith.index(5)),
        .total_bytes = @intCast(hello.len),
        .offset_bytes = 0,
        .body = hello,
    }, &fragment);
    return record.plaintext(.{
        .kind = 22,
        .epoch = 0,
        .sequence = @intCast(smith.index(4)),
    }, bytes, output);
}
