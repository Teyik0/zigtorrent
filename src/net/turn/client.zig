const std = @import("std");
pub const wire = @import("wire.zig");
const address_policy = @import("../utp/address.zig");
const IpAddress = std.Io.net.IpAddress;

pub const permissions_max = 16;
pub const packets_max = 8388608;
pub const permission_lifetime_ms = 300000;
pub const State = enum { allocating, active, releasing, closed, failed };
pub const PermissionState = enum { waiting, ready, denied };
pub const Permission = struct {
    peer: IpAddress,
    expires_ms: u64 = 0,
    refresh_ms: u64 = 0,
    state: PermissionState = .waiting,
    error_code: ?u16 = null,
};
pub const Options = struct {
    server: IpAddress,
    family: wire.Family,
    credentials: wire.Credentials,
    seed: [32]u8,
    now_ms: u64,
    connect_timeout_ms: u32 = 30000,
    lifetime_secs: u32 = 600,
};
pub const Datagram = struct { destination: IpAddress, bytes: []const u8 };
const Kind = enum { allocate, permission, refresh, release };
const Pending = struct {
    id: [12]u8 = @splat(0),
    finish_ms: u64 = 0,
    next_ms: u64 = 0,
    first_sent_ms: ?u64 = null,
    kind: Kind = .allocate,
    peer: u8 = 0,
    attempts: u8 = 0,
    nonce_retries: u8 = 0,
    authenticated: bool = false,
    active: bool = false,
};

pub const Client = struct {
    server: IpAddress,
    family: wire.Family,
    seed: [32]u8,
    username: [wire.username_bytes_max]u8 = @splat(0),
    password: [wire.password_bytes_max]u8 = @splat(0),
    challenge: wire.Challenge = .{ .realm_len = 0, .nonce_len = 0 },
    key: [16]u8 = @splat(0),
    permissions: [permissions_max]Permission = undefined,
    allocation: ?wire.Allocation = null,
    pending: Pending = .{},
    last_ms: u64,
    connect_deadline_ms: u64,
    allocation_expires_ms: u64 = 0,
    allocation_refresh_ms: u64 = 0,
    sequence: u32 = 0,
    received: u32 = 0,
    controls_sent: u32 = 0,
    data_sent: u32 = 0,
    data_received: u32 = 0,
    nonce_updates: u32 = 0,
    allocation_refreshes: u32 = 0,
    permission_refreshes: u32 = 0,
    lifetime_secs: u32,
    password_len: u16,
    username_len: u8,
    permission_count: u8 = 0,
    state: State = .allocating,
    failure: ?anyerror = null,
    key_ready: bool = false,
    may_have_allocation: bool = false,

    pub fn init(options: Options) !Client {
        try address_policy.validate_peer(options.server);
        try options.credentials.validate();
        try validate_time(options.now_ms);
        if (options.connect_timeout_ms == 0 or options.connect_timeout_ms > 60000)
            return error.TurnInvalidTimeout;
        if (options.lifetime_secs == 0 or options.lifetime_secs > wire.lifetime_secs_max)
            return error.TurnInvalidLifetime;
        var result: Client = .{
            .server = options.server,
            .family = options.family,
            .seed = options.seed,
            .last_ms = options.now_ms,
            .connect_deadline_ms = options.now_ms + options.connect_timeout_ms,
            .lifetime_secs = options.lifetime_secs,
            .username_len = @intCast(options.credentials.username.len),
            .password_len = @intCast(options.credentials.password.len),
        };
        @memcpy(result.username[0..result.username_len], options.credentials.username);
        @memcpy(result.password[0..result.password_len], options.credentials.password);
        return result;
    }

    pub fn allow_peer(self: *Client, peer: IpAddress) !u8 {
        try self.check_usable();
        try self.validate_peer(peer);
        if (self.peer_index(peer)) |index| return index;
        if (self.permission_count == permissions_max) return error.TurnPermissionsFull;
        const index = self.permission_count;
        self.permissions[index] = .{ .peer = peer };
        self.permission_count += 1;
        return index;
    }

    pub fn poll(self: *Client, now_ms: u64, output: []u8) !?Datagram {
        try self.tick(now_ms);
        if (self.state == .closed) return null;
        try self.check_buffer(output);
        if (!self.pending.active) self.schedule() catch |err| return self.fail(err);
        if (!self.pending.active or now_ms < self.pending.next_ms) return null;
        const bytes = try self.encode_pending(output);
        if (self.pending.first_sent_ms == null) self.pending.first_sent_ms = now_ms;
        self.pending.attempts += 1;
        self.pending.next_ms = now_ms + retry_delay(self.pending.attempts);
        if (self.pending.kind == .allocate and self.pending.authenticated)
            self.may_have_allocation = true;
        self.controls_sent +|= 1;
        return .{ .destination = self.server, .bytes = bytes };
    }

    pub fn send(self: *Client, options: struct {
        peer: IpAddress,
        bytes: []const u8,
        now_ms: u64,
    }, output: []u8) !Datagram {
        try self.tick(options.now_ms);
        try self.check_usable();
        if (self.state != .active) return error.TurnNotAllocated;
        try self.validate_peer(options.peer);
        if (!self.permitted(options.peer)) return error.TurnPermissionMissing;
        try self.check_buffer(options.bytes);
        try self.check_buffer(output);
        const bytes = try wire.send(.{
            .transaction = self.indication_id(),
            .peer = options.peer,
            .bytes = options.bytes,
        }, output);
        self.data_sent +%= 1;
        return .{ .destination = self.server, .bytes = bytes };
    }

    pub fn receive(self: *Client, input: struct {
        source: IpAddress,
        bytes: []const u8,
        now_ms: u64,
    }) !?wire.Data {
        try self.tick(input.now_ms);
        if (self.state == .closed) return error.TurnClosed;
        try self.check_buffer(input.bytes);
        self.received +|= 1;
        try address_policy.validate_peer(input.source);
        if (!self.server.eql(&input.source)) return error.TurnWrongSource;
        const method = try wire.stun.message_method(input.bytes);
        var attributes: [wire.stun.attributes_max]wire.stun.Attribute = undefined;
        const message = try wire.stun.parse_method(input.bytes, &attributes, method);
        if (method == .data) return self.receive_data(message);
        if (!self.pending.active or self.pending.attempts == 0 or
            method != pending_method(self.pending.kind) or
            !std.mem.eql(u8, &message.header.transaction, &self.pending.id))
            return error.TurnUnknownTransaction;
        if (message.header.class != .success and message.header.class != .failure)
            return error.TurnUnexpectedClass;
        const checked = try message.verify(.{
            .key = if (self.key_ready) &self.key else null,
            .integrity_required = message.header.class == .success,
            .fingerprint_required = false,
        });
        if (message.header.class == .failure) {
            try self.receive_failure(checked);
        } else {
            try self.receive_success(checked);
        }
        return null;
    }

    pub fn tick(self: *Client, now_ms: u64) !void {
        if (self.state == .failed) return self.failure orelse error.TurnClosed;
        if (self.state == .closed) return;
        try validate_time(now_ms);
        if (now_ms < self.last_ms) return error.ClockWentBackwards;
        self.last_ms = now_ms;
        if (self.state == .active and now_ms >= self.allocation_expires_ms)
            return self.fail(error.TurnAllocationExpired);
        if (self.state == .allocating and now_ms >= self.connect_deadline_ms)
            return self.fail(error.TurnTimeout);
        if (!self.pending.active) return;
        if (now_ms < self.pending.finish_ms and
            (self.pending.attempts < 7 or now_ms < self.pending.next_ms)) return;
        if (self.state == .releasing) {
            if (self.failure == null) self.failure = error.TurnReleaseTimeout;
            self.finish();
            return self.failure.?;
        }
        return self.fail(error.TurnTimeout);
    }

    pub fn close(self: *Client, now_ms: u64) !void {
        if (self.state == .closed or self.state == .failed) return;
        try validate_time(now_ms);
        if (now_ms < self.last_ms) return error.ClockWentBackwards;
        self.last_ms = now_ms;
        if (self.state == .releasing) return;
        try self.begin_release();
    }

    pub fn abort(self: *Client) void {
        self.finish();
    }

    pub fn permission_ready(self: *Client, peer: IpAddress, now_ms: u64) !bool {
        try self.tick(now_ms);
        try self.validate_peer(peer);
        return self.state == .active and self.permitted(peer);
    }

    fn permitted(self: *const Client, peer: IpAddress) bool {
        const index = self.peer_index(peer) orelse return false;
        const permission = self.permissions[index];
        return permission.state == .ready and permission.expires_ms > self.last_ms;
    }

    fn peer_index(self: *const Client, peer: IpAddress) ?u8 {
        for (self.permissions[0..self.permission_count], 0..) |permission, index| {
            if (same_ip(permission.peer, peer)) return @intCast(index);
        }
        return null;
    }

    fn validate_peer(self: *const Client, peer: IpAddress) !void {
        try address_policy.validate_peer(peer);
        if ((peer == .ip6) != (self.family == .ip6)) return error.TurnAddressFamily;
    }

    fn schedule(self: *Client) !void {
        if (self.state == .allocating) return self.begin(.allocate, 0);
        if (self.state != .active) return;
        if (self.last_ms >= self.allocation_refresh_ms) return self.begin(.refresh, 0);
        for (self.permissions[0..self.permission_count], 0..) |permission, index| {
            if (permission.state != .denied and self.last_ms >= permission.refresh_ms)
                return self.begin(.permission, @intCast(index));
        }
    }

    fn begin(self: *Client, kind: Kind, peer: u8) !void {
        const id = if (kind == .release) self.release_id(0) else try self.peek_id();
        if (kind != .release) self.sequence += 1;
        const deadline = switch (self.state) {
            .allocating => self.connect_deadline_ms,
            .active => self.allocation_expires_ms,
            else => self.last_ms + 5000,
        };
        self.pending = .{
            .kind = kind,
            .peer = peer,
            .id = id,
            .active = true,
            .authenticated = self.key_ready,
            .next_ms = self.last_ms,
            .finish_ms = @min(deadline, self.last_ms + 39500),
        };
    }

    fn encode_pending(self: *const Client, output: []u8) ![]const u8 {
        const authentication: ?wire.Authentication = if (self.key_ready) .{
            .username = self.username[0..self.username_len],
            .realm = self.challenge.realm(),
            .nonce = self.challenge.nonce(),
            .key = self.key,
        } else null;
        return switch (self.pending.kind) {
            .allocate => wire.allocate(.{
                .transaction = self.pending.id,
                .family = self.family,
                .lifetime_secs = self.lifetime_secs,
                .authentication = authentication,
            }, output),
            .refresh, .release => wire.refresh(.{
                .transaction = self.pending.id,
                .authentication = authentication orelse return error.TurnNotAuthenticated,
                .lifetime_secs = if (self.pending.kind == .release) 0 else self.lifetime_secs,
            }, output),
            .permission => wire.permission(.{
                .transaction = self.pending.id,
                .authentication = authentication orelse return error.TurnNotAuthenticated,
                .peer = self.permissions[self.pending.peer].peer,
            }, output),
        };
    }

    fn receive_data(self: *Client, message: wire.stun.Message) !?wire.Data {
        if (self.state != .active) return error.TurnNotAllocated;
        const checked = try message.verify(.{
            .integrity_required = false,
            .fingerprint_required = false,
        });
        const data = try wire.decode_data(checked);
        try self.validate_peer(data.peer);
        if (!self.permitted(data.peer)) return error.TurnPermissionMissing;
        self.data_received +|= 1;
        return data;
    }

    fn receive_failure(self: *Client, checked: wire.stun.Checked) !void {
        const code = try wire.error_code(checked);
        if (code == 401 or code == 438) return self.receive_challenge(checked, code);
        if (!checked.integrity_verified) return error.StunMissingIntegrity;
        if (self.pending.kind == .release and code == 437) {
            self.finish();
            return;
        }
        if (self.pending.kind == .permission) {
            self.permissions[self.pending.peer].state = .denied;
            self.permissions[self.pending.peer].error_code = code;
            self.pending.active = false;
            return;
        }
        return self.fail(if (code == 437) error.TurnAllocationLost else error.TurnServerRejected);
    }

    fn receive_challenge(self: *Client, checked: wire.stun.Checked, code: u16) !void {
        if (code == 401 and self.key_ready) return self.fail(error.TurnAuthenticationFailed);
        if (code == 438 and !self.key_ready) return self.fail(error.TurnUnexpectedChallenge);
        if (self.pending.nonce_retries == 3) return self.fail(error.TurnChallengeLimit);
        const next = wire.decode_challenge(checked) catch |err| return self.fail(err);
        if (self.key_ready and !std.mem.eql(u8, next.realm(), self.challenge.realm()))
            return self.fail(error.TurnRealmChanged);
        const id = if (self.pending.kind == .release)
            self.release_id(self.pending.nonce_retries + 1)
        else
            self.peek_id() catch |err| return self.fail(err);
        if (self.pending.kind != .release) self.sequence += 1;
        self.challenge = next;
        if (!self.key_ready) {
            self.key = try wire.long_term_key(.{
                .username = self.username[0..self.username_len],
                .password = self.password[0..self.password_len],
            }, self.challenge.realm());
            self.key_ready = true;
            std.crypto.secureZero(u8, &self.password);
            self.password_len = 0;
        }
        self.pending.id = id;
        self.pending.nonce_retries += 1;
        self.pending.authenticated = true;
        self.pending.attempts = 0;
        self.pending.first_sent_ms = null;
        self.pending.next_ms = self.last_ms;
        self.nonce_updates += 1;
    }

    fn receive_success(self: *Client, checked: wire.stun.Checked) !void {
        const sent_ms = self.pending.first_sent_ms orelse return error.TurnUnknownTransaction;
        switch (self.pending.kind) {
            .allocate => {
                const allocation = try wire.decode_allocation(checked);
                if ((allocation.relayed == .ip6) != (self.family == .ip6) or
                    !address_policy.same_family(allocation.mapped, self.server))
                    return error.TurnAddressFamily;
                try self.accept_lifetime(sent_ms, allocation.lifetime_secs);
                self.allocation = allocation;
                self.state = .active;
            },
            .refresh => {
                const seconds = try wire.decode_lifetime(checked);
                try self.accept_lifetime(sent_ms, seconds);
                if (self.allocation) |*allocation| allocation.lifetime_secs = seconds;
                self.allocation_refreshes += 1;
            },
            .permission => {
                try wire.decode_permission(checked);
                const expires_ms = sent_ms + permission_lifetime_ms;
                if (self.last_ms >= expires_ms) return error.TurnPermissionExpired;
                if (self.permissions[self.pending.peer].state == .ready)
                    self.permission_refreshes += 1;
                self.permissions[self.pending.peer].state = .ready;
                self.permissions[self.pending.peer].expires_ms = expires_ms;
                self.permissions[self.pending.peer].refresh_ms = sent_ms +
                    permission_lifetime_ms / 2;
            },
            .release => {
                if (try wire.decode_lifetime(checked) != 0) return error.TurnReleaseFailed;
                self.finish();
                return;
            },
        }
        self.pending.active = false;
    }

    fn accept_lifetime(self: *Client, sent_ms: u64, seconds: u32) !void {
        const duration_ms = @as(u64, seconds) * 1000;
        if (seconds == 0 or self.last_ms >= sent_ms + duration_ms)
            return self.fail(error.TurnAllocationExpired);
        self.allocation_expires_ms = sent_ms + duration_ms;
        self.allocation_refresh_ms = sent_ms + duration_ms / 2;
    }

    fn begin_release(self: *Client) !void {
        self.permission_count = 0;
        std.crypto.secureZero(u8, &self.password);
        self.password_len = 0;
        if (!self.may_have_allocation or !self.key_ready) {
            self.finish();
            return;
        }
        self.state = .releasing;
        self.begin(.release, 0) catch |err| {
            if (self.failure == null) self.failure = err;
            self.finish();
            return err;
        };
    }

    fn fail(self: *Client, err: anyerror) anyerror {
        if (self.failure == null) self.failure = err;
        if (self.state != .releasing) self.begin_release() catch {};
        return self.failure.?;
    }

    fn finish(self: *Client) void {
        std.crypto.secureZero(u8, &self.seed);
        std.crypto.secureZero(u8, &self.username);
        std.crypto.secureZero(u8, &self.password);
        std.crypto.secureZero(u8, &self.key);
        std.crypto.secureZero(u8, std.mem.asBytes(&self.challenge));
        self.pending = .{};
        self.permission_count = 0;
        self.allocation = null;
        self.key_ready = false;
        self.may_have_allocation = false;
        self.username_len = 0;
        self.password_len = 0;
        self.state = if (self.failure == null) .closed else .failed;
    }

    fn check_usable(self: *const Client) !void {
        if (self.failure) |err| return err;
        if (self.state == .closed) return error.TurnClosed;
        if (self.state == .releasing) return error.TurnClosing;
    }

    fn peek_id(self: *const Client) ![12]u8 {
        if (self.sequence == packets_max) return error.TurnSequenceExhausted;
        var input: [4]u8 = undefined;
        std.mem.writeInt(u32, &input, self.sequence, .big);
        var mac = std.crypto.auth.hmac.sha2.HmacSha256.init(&self.seed);
        mac.update("TURN transaction");
        mac.update(&input);
        var tag: [32]u8 = undefined;
        mac.final(&tag);
        return tag[0..12].*;
    }

    fn indication_id(self: *const Client) [12]u8 {
        var input: [4]u8 = undefined;
        std.mem.writeInt(u32, &input, self.data_sent, .big);
        var mac = std.crypto.auth.hmac.sha2.HmacSha256.init(&self.seed);
        mac.update("TURN indication");
        mac.update(&input);
        var tag: [32]u8 = undefined;
        mac.final(&tag);
        return tag[0..12].*;
    }

    fn release_id(self: *const Client, nonce_index: u8) [12]u8 {
        var mac = std.crypto.auth.hmac.sha2.HmacSha256.init(&self.seed);
        mac.update("TURN release");
        mac.update(&.{nonce_index});
        var tag: [32]u8 = undefined;
        mac.final(&tag);
        return tag[0..12].*;
    }

    fn check_buffer(self: *const Client, bytes: []const u8) !void {
        if (overlap(std.mem.asBytes(self), bytes)) return error.TurnAliasedInput;
    }
};

fn pending_method(kind: Kind) wire.stun.Method {
    return switch (kind) {
        .allocate => .allocate,
        .permission => .create_permission,
        .refresh, .release => .refresh,
    };
}

fn retry_delay(attempts: u8) u64 {
    if (attempts == 7) return 8000;
    return @as(u64, 500) << @as(u6, @intCast(attempts - 1));
}

fn validate_time(now_ms: u64) !void {
    if (now_ms > std.math.maxInt(u64) - 4000000) return error.InvalidClock;
}

fn same_ip(first: IpAddress, second: IpAddress) bool {
    if (!address_policy.same_family(first, second)) return false;
    return switch (first) {
        .ip4 => |address| std.mem.eql(u8, &address.bytes, &second.ip4.bytes),
        .ip6 => |address| std.mem.eql(u8, &address.bytes, &second.ip6.bytes),
    };
}

fn overlap(first: []const u8, second: []const u8) bool {
    if (first.len == 0 or second.len == 0) return false;
    const a = @intFromPtr(first.ptr);
    const b = @intFromPtr(second.ptr);
    return if (a <= b) b - a < first.len else a - b < second.len;
}

const Fixture = struct {
    client: Client,
    now_ms: u64 = 0,
    output: [2048]u8 = undefined,
    input: [2048]u8 = undefined,

    fn init() !Fixture {
        return .{ .client = try Client.init(.{
            .server = .{ .ip4 = .loopback(3478) },
            .family = .ip4,
            .credentials = .{ .username = "user", .password = "password" },
            .seed = @splat(0x82),
            .now_ms = 0,
        }) };
    }

    fn poll(self: *Fixture) !?Datagram {
        return self.client.poll(self.now_ms, &self.output);
    }

    fn reply(self: *Fixture, options: struct {
        class: wire.stun.Class = .success,
        attributes: []const wire.stun.Input = &.{},
        authenticated: bool = true,
    }) !void {
        const bytes = try wire.stun.encode_method(.{
            .header = .{ .class = options.class, .transaction = self.client.pending.id },
            .attributes = options.attributes,
            .key = if (options.authenticated) &self.client.key else null,
        }, pending_method(self.client.pending.kind), &self.input);
        _ = try self.client.receive(.{
            .source = self.client.server,
            .bytes = bytes,
            .now_ms = self.now_ms,
        });
    }

    fn challenge(self: *Fixture, code: u8, nonce: []const u8) !void {
        return self.reply(.{
            .class = .failure,
            .authenticated = false,
            .attributes = &.{
                .{ .kind = 9, .value = &.{ 0, 0, 4, code } },
                .{ .kind = 0x14, .value = "realm" },
                .{ .kind = 0x15, .value = nonce },
            },
        });
    }

    fn allocate(self: *Fixture, lifetime_secs: u32) !void {
        _ = try self.poll();
        try self.challenge(1, "nonce");
        _ = try self.poll();
        var relayed: [20]u8 = undefined;
        var mapped: [20]u8 = undefined;
        var lifetime: [4]u8 = undefined;
        std.mem.writeInt(u32, &lifetime, lifetime_secs, .big);
        const first = try wire.stun.encode_xor_address(
            .{ .ip4 = .loopback(51000) },
            self.client.pending.id,
            &relayed,
        );
        const second = try wire.stun.encode_xor_address(
            .{ .ip4 = .loopback(40000) },
            self.client.pending.id,
            &mapped,
        );
        try self.reply(.{ .attributes = &.{
            .{ .kind = 0x16, .value = first },     .{ .kind = 0x20, .value = second },
            .{ .kind = 0x0d, .value = &lifetime },
        } });
    }

    fn permit(self: *Fixture, peer: IpAddress) !void {
        _ = try self.client.allow_peer(peer);
        _ = try self.poll();
        try self.reply(.{});
    }

    fn data(self: *Fixture, peer: IpAddress, payload: []const u8) !wire.Data {
        var value: [20]u8 = undefined;
        const transaction: [12]u8 = @splat(0x12);
        const address = try wire.stun.encode_xor_address(peer, transaction, &value);
        const bytes = try wire.stun.encode_method(.{
            .header = .{ .class = .indication, .transaction = transaction },
            .attributes = &.{
                .{ .kind = 0x12, .value = address }, .{ .kind = 0x13, .value = payload },
            },
        }, .data, &self.input);
        return (try self.client.receive(.{
            .source = self.client.server,
            .bytes = bytes,
            .now_ms = self.now_ms,
        })) orelse error.MissingData;
    }
};

test "TURN client: allocation permissions by IP and data during pending control stay separate" {
    var fixture = try Fixture.init();
    try fixture.allocate(600);
    const peer: IpAddress = .{ .ip4 = .loopback(5000) };
    try fixture.permit(peer);
    var different_port = peer;
    different_port.setPort(6000);
    try std.testing.expectEqual(@as(u8, 0), try fixture.client.allow_peer(different_port));
    try std.testing.expectEqual(@as(u8, 1), fixture.client.permission_count);
    _ = try fixture.client.send(.{
        .peer = different_port,
        .bytes = "inner DTLS",
        .now_ms = fixture.now_ms,
    }, &fixture.output);
    fixture.now_ms = 150000;
    _ = try fixture.poll();
    const pending_id = fixture.client.pending.id;
    try std.testing.expectEqual(Kind.permission, fixture.client.pending.kind);
    const data = try fixture.data(different_port, "borrowed inner packet");
    try std.testing.expectEqualStrings("borrowed inner packet", data.bytes);
    try std.testing.expectEqualSlices(u8, &pending_id, &fixture.client.pending.id);
    try fixture.reply(.{});
    try std.testing.expectEqual(@as(u64, 450000), fixture.client.permissions[0].expires_ms);
}

test "TURN client: received and relayed statistics saturate without ending the allocation" {
    var fixture = try Fixture.init();
    try fixture.allocate(600);
    const peer: IpAddress = .{ .ip4 = .loopback(5000) };
    try fixture.permit(peer);
    fixture.client.received = packets_max;
    fixture.client.data_received = std.math.maxInt(u32);
    fixture.client.data_sent = std.math.maxInt(u32);
    const data = try fixture.data(peer, "past the old budget");
    try std.testing.expectEqualStrings("past the old budget", data.bytes);
    _ = try fixture.client.send(.{ .peer = peer, .bytes = "wraps", .now_ms = 0 }, &fixture.output);
    try std.testing.expectEqual(@as(u32, 0), fixture.client.data_sent);
    try std.testing.expectEqual(std.math.maxInt(u32), fixture.client.data_received);
    try std.testing.expectEqual(State.active, fixture.client.state);
}

test "TURN client: retransmissions are exact and challenge updates change transaction only once" {
    var fixture = try Fixture.init();
    const first = (try fixture.poll()).?;
    var saved: [2048]u8 = undefined;
    @memcpy(saved[0..first.bytes.len], first.bytes);
    fixture.now_ms = 500;
    const second = (try fixture.poll()).?;
    try std.testing.expectEqualSlices(u8, saved[0..first.bytes.len], second.bytes);
    const before = fixture.client.pending.id;
    try fixture.challenge(1, "nonce");
    try std.testing.expect(!std.mem.eql(u8, &before, &fixture.client.pending.id));
    try std.testing.expect(std.mem.allEqual(u8, &fixture.client.password, 0));
    _ = try fixture.poll();
    try fixture.challenge(38, "new-nonce");
    try std.testing.expectEqualStrings("new-nonce", fixture.client.challenge.nonce());
    try std.testing.expectEqual(@as(u64, 30000), fixture.client.pending.finish_ms);
}

test "TURN client: request timestamps bound expiry despite late replies" {
    var fixture = try Fixture.init();
    try fixture.allocate(600);
    const peer: IpAddress = .{ .ip4 = .loopback(5000) };
    _ = try fixture.client.allow_peer(peer);
    fixture.now_ms = 100;
    _ = try fixture.poll();
    fixture.now_ms = 200;
    try fixture.reply(.{});
    try std.testing.expectEqual(@as(u64, 300100), fixture.client.permissions[0].expires_ms);
    fixture.now_ms = 300100;
    try std.testing.expect(!try fixture.client.permission_ready(peer, fixture.now_ms));
    try std.testing.expectError(error.TurnPermissionMissing, fixture.client.send(.{
        .peer = peer,
        .bytes = "blocked",
        .now_ms = fixture.now_ms,
    }, &fixture.output));
}

test "TURN client: close revokes data and erases credentials after authenticated ACK" {
    var fixture = try Fixture.init();
    try fixture.allocate(600);
    try fixture.client.close(1);
    fixture.now_ms = 1;
    try std.testing.expectEqual(State.releasing, fixture.client.state);
    try std.testing.expectError(error.TurnClosing, fixture.client.allow_peer(.{
        .ip4 = .loopback(5000),
    }));
    _ = try fixture.poll();
    try std.testing.expectEqual(Kind.release, fixture.client.pending.kind);
    try fixture.reply(.{ .attributes = &.{.{ .kind = 0x0d, .value = &.{ 0, 0, 0, 0 } }} });
    try std.testing.expectEqual(State.closed, fixture.client.state);
    try std.testing.expect(std.mem.allEqual(u8, &fixture.client.key, 0));
    try std.testing.expect(std.mem.allEqual(u8, &fixture.client.seed, 0));
    try std.testing.expect(std.mem.allEqual(u8, &fixture.client.username, 0));
    try std.testing.expectEqual(null, try fixture.poll());
}

test "TURN client: unauthenticated allocation mismatch cannot acknowledge release" {
    var fixture = try Fixture.init();
    try fixture.allocate(600);
    try fixture.client.close(0);
    _ = try fixture.poll();
    const attributes: []const wire.stun.Input = &.{.{
        .kind = 9,
        .value = &.{ 0, 0, 4, 37 },
    }};
    try std.testing.expectError(error.StunMissingIntegrity, fixture.reply(.{
        .class = .failure,
        .attributes = attributes,
        .authenticated = false,
    }));
    try std.testing.expectEqual(State.releasing, fixture.client.state);
    try std.testing.expect(fixture.client.key_ready);
    try fixture.reply(.{ .class = .failure, .attributes = attributes });
    try std.testing.expectEqual(State.closed, fixture.client.state);
    try std.testing.expect(std.mem.allEqual(u8, &fixture.client.key, 0));
}

test "TURN client: failures revoke data immediately but keep bounded release and original reason" {
    var fixture = try Fixture.init();
    try fixture.allocate(1);
    fixture.now_ms = 1000;
    try std.testing.expectError(error.TurnAllocationExpired, fixture.poll());
    try std.testing.expectEqual(State.releasing, fixture.client.state);
    _ = try fixture.poll();
    fixture.now_ms = 6000;
    try std.testing.expectError(error.TurnAllocationExpired, fixture.poll());
    try std.testing.expectEqual(State.failed, fixture.client.state);
    fixture.client.abort();
    try std.testing.expectError(error.TurnAllocationExpired, fixture.poll());
    try std.testing.expect(std.mem.allEqual(u8, &fixture.client.key, 0));
}

test "TURN client: source transaction integrity alias clock and resource bounds reject" {
    var fixture = try Fixture.init();
    try std.testing.expectError(error.TurnAliasedInput, fixture.client.poll(
        0,
        std.mem.asBytes(&fixture.client),
    ));
    try std.testing.expectError(error.BufferTooSmall, fixture.client.poll(0, &.{}));
    try std.testing.expectEqual(@as(u8, 0), fixture.client.pending.attempts);
    _ = try fixture.poll();
    try std.testing.expectError(error.TurnWrongSource, fixture.client.receive(.{
        .source = .{ .ip4 = .loopback(3479) },
        .bytes = "",
        .now_ms = 0,
    }));
    try fixture.client.tick(1);
    try std.testing.expectError(error.ClockWentBackwards, fixture.client.tick(0));
    try std.testing.expectError(error.InvalidClock, fixture.client.tick(std.math.maxInt(u64)));
    for (0..permissions_max) |index| {
        const peer: IpAddress = .{ .ip4 = .{
            .bytes = .{ 192, 0, 2, @intCast(index + 1) },
            .port = 5000,
        } };
        _ = try fixture.client.allow_peer(peer);
    }
    try std.testing.expectError(error.TurnPermissionsFull, fixture.client.allow_peer(.{
        .ip4 = .loopback(5000),
    }));
    fixture.client.abort();
    try std.testing.expectEqual(State.closed, fixture.client.state);
}

test "TURN client: data indications keep their own namespace and control exhaustion releases" {
    var fixture = try Fixture.init();
    try fixture.allocate(600);
    const peer: IpAddress = .{ .ip4 = .loopback(5000) };
    try fixture.permit(peer);
    const control_sequence = fixture.client.sequence;
    var previous: ?[12]u8 = null;
    for (0..3) |_| {
        const sent = try fixture.client.send(.{
            .peer = peer,
            .bytes = "relayed",
            .now_ms = 0,
        }, &fixture.output);
        const id = sent.bytes[8..20].*;
        if (previous) |value| try std.testing.expect(!std.mem.eql(u8, &value, &id));
        try std.testing.expect(!std.mem.eql(u8, &fixture.client.pending.id, &id));
        previous = id;
    }
    try std.testing.expectEqual(control_sequence, fixture.client.sequence);
    fixture.client.sequence = packets_max;
    _ = try fixture.client.send(.{ .peer = peer, .bytes = "still", .now_ms = 0 }, &fixture.output);
    _ = try fixture.client.allow_peer(.{ .ip4 = .{ .bytes = .{ 192, 0, 2, 1 }, .port = 6000 } });
    try std.testing.expectError(error.TurnSequenceExhausted, fixture.poll());
    try std.testing.expectEqual(State.releasing, fixture.client.state);
    _ = try fixture.poll();
    try std.testing.expectEqual(Kind.release, fixture.client.pending.kind);
    const first = fixture.client.pending.id;
    try fixture.challenge(38, "release-nonce");
    try std.testing.expect(!std.mem.eql(u8, &first, &fixture.client.pending.id));
    _ = try fixture.poll();
    try fixture.reply(.{ .attributes = &.{.{ .kind = 0x0d, .value = &.{ 0, 0, 0, 0 } }} });
    try std.testing.expectEqual(State.failed, fixture.client.state);
    try std.testing.expectEqual(error.TurnSequenceExhausted, fixture.client.failure.?);
}

test "TURN client: one denied permission does not admit that peer or stop other peers" {
    var fixture = try Fixture.init();
    try fixture.allocate(600);
    const denied: IpAddress = .{ .ip4 = .loopback(5000) };
    const allowed: IpAddress = .{ .ip4 = .{ .bytes = .{ 192, 0, 2, 1 }, .port = 6000 } };
    _ = try fixture.client.allow_peer(denied);
    _ = try fixture.client.allow_peer(allowed);
    _ = try fixture.poll();
    try fixture.reply(.{ .class = .failure, .attributes = &.{
        .{ .kind = 9, .value = &.{ 0, 0, 4, 3 } },
    } });
    try std.testing.expectEqual(PermissionState.denied, fixture.client.permissions[0].state);
    _ = try fixture.poll();
    try fixture.reply(.{});
    try std.testing.expectError(error.TurnPermissionMissing, fixture.client.send(.{
        .peer = denied,
        .bytes = "blocked",
        .now_ms = 0,
    }, &fixture.output));
    _ = try fixture.client.send(.{
        .peer = allowed,
        .bytes = "allowed",
        .now_ms = 0,
    }, &fixture.output);
    try std.testing.expectEqual(@as(?anyerror, null), fixture.client.failure);
}

test "TURN client: data before permission and authenticated wrong method cannot complete control" {
    var fixture = try Fixture.init();
    try fixture.allocate(600);
    const peer: IpAddress = .{ .ip4 = .loopback(5000) };
    try std.testing.expectError(error.TurnPermissionMissing, fixture.data(peer, "forbidden"));
    _ = try fixture.client.allow_peer(peer);
    _ = try fixture.poll();
    const id = fixture.client.pending.id;
    const bytes = try wire.stun.encode(.{
        .header = .{ .class = .success, .transaction = id },
        .attributes = &.{},
        .key = &fixture.client.key,
    }, &fixture.input);
    try std.testing.expectError(error.TurnUnknownTransaction, fixture.client.receive(.{
        .source = fixture.client.server,
        .bytes = bytes,
        .now_ms = 0,
    }));
    try std.testing.expect(fixture.client.pending.active);
    try std.testing.expectEqual(PermissionState.waiting, fixture.client.permissions[0].state);
}

test "TURN client: hostile interleaved lifecycle operations stay bounded" {
    try std.testing.fuzz({}, fuzz_lifecycle, .{});
}

fn fuzz_lifecycle(_: void, smith: *std.testing.Smith) !void {
    var fixture = try Fixture.init();
    try fixture.allocate(600);
    const peer: IpAddress = .{ .ip4 = .loopback(5000) };
    try fixture.permit(peer);
    var bytes: [2049]u8 = undefined;
    for (0..32) |_| {
        fixture.now_ms += smith.index(20000);
        switch (smith.index(5)) {
            0 => {
                _ = fixture.poll() catch {};
            },
            1 => {
                const input = bytes[0..smith.index(bytes.len + 1)];
                for (input) |*byte| byte.* = smith.value(u8);
                _ = fixture.client.receive(.{
                    .source = fixture.client.server,
                    .bytes = input,
                    .now_ms = fixture.now_ms,
                }) catch {};
            },
            2 => {
                fixture.client.close(fixture.now_ms) catch {};
            },
            3 => {
                _ = fixture.client.send(.{
                    .peer = peer,
                    .bytes = "bounded",
                    .now_ms = fixture.now_ms,
                }, &fixture.output) catch {};
            },
            else => {
                _ = fixture.data(peer, "borrowed") catch {};
            },
        }
        try std.testing.expect(fixture.client.permission_count <= permissions_max);
    }
    fixture.client.abort();
    try std.testing.expect(std.mem.allEqual(u8, &fixture.client.seed, 0));
    try std.testing.expect(std.mem.allEqual(u8, &fixture.client.key, 0));
}
