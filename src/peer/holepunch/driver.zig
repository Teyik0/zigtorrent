const std = @import("std");
const wire = @import("message.zig");
const address_policy = @import("../../net/utp/address.zig");
const lazy_memory = @import("../../io/lazy_memory.zig");

pub const Endpoint = wire.Endpoint;
pub const ErrorCode = wire.ErrorCode;
pub const peers_max = 256;
pub const introductions_max = 256;
pub const attempts_max = 16;
pub const actions_max = 64;
pub const attempt_timeout_ms: u64 = 10000;
pub const window_ms: u64 = 10000;
pub const relay_per_peer_max: u16 = 8;
pub const relay_global_max: u16 = 64;
pub const connect_per_relay_max: u16 = 4;
pub const connect_global_max: u16 = 16;

pub const Role = enum { initiator, target };

pub const Action = union(enum) {
    send: Send,
    dial: Dial,
    failed: Failure,

    pub const Send = struct { peer_id: u64, extension_id: u8, message: wire.Message };
    pub const Dial = struct { endpoint: Endpoint, relay_id: u64, deadline_ms: u64, role: Role };
    pub const Failure = struct { endpoint: Endpoint, relay_id: u64, code: ?ErrorCode };

    pub fn encode_frame(self: Action, output: []u8) ![]const u8 {
        if (self != .send) return error.ExpectedSend;
        return wire.encode_frame(.{
            .extension_id = self.send.extension_id,
            .message = self.send.message,
        }, output);
    }
};

pub const Outcome = enum {
    rendezvous_queued,
    holepunch_failed,
    no_introducer,
    already_pending,
    already_connected,
    disabled,
};

pub const Options = struct {
    self_endpoints: []const Endpoint = &.{},
    accept_unsolicited_connect: bool = true,
    relay_enabled: bool = true,
};

pub const Counters = struct {
    rendezvous_relayed: u64 = 0,
    rendezvous_refused: u64 = 0,
    rendezvous_rate_limited: u64 = 0,
    rendezvous_bridging_ignored: u64 = 0,
    connect_ignored: u64 = 0,
    connect_rate_limited: u64 = 0,
    dials: u64 = 0,
    failures: u64 = 0,
    stale_sends: u64 = 0,
};

const Window = struct {
    start_ms: u64 = 0,
    count: u16 = 0,

    fn admit(self: *Window, now_ms: u64, count_max: u16) bool {
        if (now_ms -| self.start_ms >= window_ms) {
            self.start_ms = now_ms;
            self.count = 0;
        }
        if (self.count >= count_max) return false;
        self.count += 1;
        return true;
    }
};

const PeerSlot = struct {
    active: bool = false,
    id: u64 = 0,
    endpoint: Endpoint = undefined,
    remote_extension_id: u8 = 0,
    rendezvous: Window = .{},
    connects: Window = .{},
};

const Introduction = struct {
    active: bool = false,
    relay_id: u64 = 0,
    endpoint: Endpoint = undefined,
    flags: u8 = 0,
};

const Phase = enum { free, awaiting_connect, dialing };

const Attempt = struct {
    phase: Phase = .free,
    endpoint: Endpoint = undefined,
    relay_id: u64 = 0,
    deadline_ms: u64 = 0,
    role: Role = .initiator,
};

pub const Driver = struct {
    options: Options = .{},
    peers: [peers_max]PeerSlot = @splat(.{}),
    introductions: [introductions_max]Introduction = @splat(.{}),
    introduction_next: u16 = 0,
    attempts: [attempts_max]Attempt = @splat(.{}),
    actions: [actions_max]Action = undefined,
    action_head: u8 = 0,
    action_count: u8 = 0,
    relay_window: Window = .{},
    connect_window: Window = .{},
    counters: Counters = .{},

    pub fn init(self: *Driver, options: Options) void {
        lazy_memory.reset_defaults(Driver, self);
        self.options = options;
    }

    pub fn on_peer_connected(self: *Driver, peer_id: u64, endpoint: Endpoint) !void {
        if (self.find_peer(peer_id) != null) return error.DuplicatePeer;
        try address_policy.validate_peer(endpoint);
        for (&self.peers) |*slot| {
            if (slot.active) continue;
            slot.* = .{ .active = true, .id = peer_id, .endpoint = endpoint };
            self.release_dial(endpoint);
            return;
        }
        return error.PeerCapacity;
    }

    pub fn on_extension_handshake(self: *Driver, peer_id: u64, extension_id: ?u8) !void {
        const slot = self.find_peer(peer_id) orelse return error.UnknownPeer;
        const id = extension_id orelse return;
        slot.remote_extension_id = id;
        if (id == 0) self.cancel_relay(peer_id);
    }

    pub fn on_peer_disconnected(self: *Driver, peer_id: u64) void {
        const slot = self.find_peer(peer_id) orelse return;
        slot.active = false;
        for (&self.introductions) |*entry| {
            if (entry.active and entry.relay_id == peer_id) entry.active = false;
        }
        self.cancel_relay(peer_id);
    }

    pub fn on_pex_peer(self: *Driver, relay_id: u64, endpoint: Endpoint, flags: u8) !void {
        _ = self.find_peer(relay_id) orelse return error.UnknownPeer;
        try address_policy.validate_peer(endpoint);
        for (&self.introductions) |*entry| {
            if (entry.active and entry.relay_id == relay_id and entry.endpoint.eql(&endpoint)) {
                entry.flags = flags;
                return;
            }
        }
        self.introductions[self.introduction_next] = .{
            .active = true,
            .relay_id = relay_id,
            .endpoint = endpoint,
            .flags = flags,
        };
        self.introduction_next = (self.introduction_next + 1) % introductions_max;
    }

    pub fn on_pex_dropped(self: *Driver, relay_id: u64, endpoint: Endpoint) void {
        for (&self.introductions) |*entry| {
            if (entry.active and entry.relay_id == relay_id and entry.endpoint.eql(&endpoint))
                entry.active = false;
        }
    }

    pub fn on_connect_failed(self: *Driver, endpoint: Endpoint, now_ms: u64) !Outcome {
        self.expire(now_ms);
        if (self.find_attempt(endpoint)) |attempt| {
            if (attempt.phase == .awaiting_connect) return .already_pending;
            attempt.phase = .free;
            self.counters.failures +|= 1;
            return .holepunch_failed;
        }
        if (self.find_peer_by_endpoint(endpoint) != null) return .already_connected;
        const introducer = self.find_introducer(endpoint) orelse return .no_introducer;
        const attempt = self.free_attempt() orelse return error.AttemptCapacity;
        if (self.action_count == actions_max) return error.ActionQueueFull;
        attempt.* = .{
            .phase = .awaiting_connect,
            .endpoint = endpoint,
            .relay_id = introducer.id,
            .deadline_ms = now_ms + attempt_timeout_ms,
            .role = .initiator,
        };
        self.push(.{ .send = .{
            .peer_id = introducer.id,
            .extension_id = introducer.remote_extension_id,
            .message = .{ .kind = .rendezvous, .endpoint = endpoint },
        } });
        return .rendezvous_queued;
    }

    pub fn on_dial_finished(self: *Driver, endpoint: Endpoint) void {
        self.release_dial(endpoint);
    }

    pub fn on_extension_message(
        self: *Driver,
        peer_id: u64,
        payload: []const u8,
        now_ms: u64,
    ) !void {
        const slot = self.find_peer(peer_id) orelse return error.UnknownPeer;
        if (slot.remote_extension_id == 0) return;
        const message = try wire.decode(payload);
        self.expire(now_ms);
        switch (message.kind) {
            .rendezvous => try self.relay(slot, message.endpoint, now_ms),
            .connect => try self.connect(slot, message.endpoint, now_ms),
            .failed => self.refused(slot, message),
        }
    }

    pub fn tick(self: *Driver, now_ms: u64) void {
        self.expire(now_ms);
    }

    pub fn poll(self: *Driver, sink: []Action) []Action {
        var written: usize = 0;
        while (written < sink.len and self.action_count != 0) {
            const action = self.actions[self.action_head];
            self.action_head = @intCast((@as(usize, self.action_head) + 1) % actions_max);
            self.action_count -= 1;
            if (self.refresh(action)) |current| {
                sink[written] = current;
                written += 1;
            }
        }
        return sink[0..written];
    }

    pub fn pending_actions(self: *const Driver) usize {
        return self.action_count;
    }

    fn refresh(self: *Driver, action: Action) ?Action {
        if (action != .send) return action;
        const slot = self.find_peer(action.send.peer_id) orelse {
            self.counters.stale_sends +|= 1;
            return null;
        };
        if (slot.remote_extension_id == 0) {
            self.counters.stale_sends +|= 1;
            return null;
        }
        var current = action;
        current.send.extension_id = slot.remote_extension_id;
        return current;
    }

    fn relay(self: *Driver, source: *PeerSlot, endpoint: Endpoint, now_ms: u64) !void {
        if (!self.options.relay_enabled) return;
        if (!source.rendezvous.admit(now_ms, relay_per_peer_max) or
            !self.relay_window.admit(now_ms, relay_global_max))
        {
            self.counters.rendezvous_rate_limited +|= 1;
            return;
        }
        const target = switch (self.relay_target(source, endpoint)) {
            .refuse => |code| return self.refuse(source, endpoint, code),
            .target => |slot| slot,
        };
        if (wire.is_local(endpoint) != wire.is_local(source.endpoint)) {
            self.counters.rendezvous_bridging_ignored +|= 1;
            return;
        }
        if (self.action_count + 2 > actions_max) return error.ActionQueueFull;
        self.counters.rendezvous_relayed +|= 1;
        self.push(.{ .send = .{
            .peer_id = source.id,
            .extension_id = source.remote_extension_id,
            .message = .{ .kind = .connect, .endpoint = endpoint },
        } });
        self.push(.{ .send = .{
            .peer_id = target.id,
            .extension_id = target.remote_extension_id,
            .message = .{ .kind = .connect, .endpoint = source.endpoint },
        } });
    }

    const RelayTarget = union(enum) { refuse: ErrorCode, target: *PeerSlot };

    fn relay_target(self: *Driver, source: *const PeerSlot, endpoint: Endpoint) RelayTarget {
        if (self.is_self(endpoint)) return .{ .refuse = .no_self };
        if (!address_policy.same_family(endpoint, source.endpoint))
            return .{ .refuse = .no_such_peer };
        const target = self.find_peer_by_endpoint(endpoint) orelse
            return .{ .refuse = .not_connected };
        if (target.remote_extension_id == 0) return .{ .refuse = .no_support };
        if (target.id == source.id) return .{ .refuse = .no_self };
        return .{ .target = target };
    }

    fn refuse(self: *Driver, source: *const PeerSlot, endpoint: Endpoint, code: ErrorCode) !void {
        if (self.action_count == actions_max) return error.ActionQueueFull;
        self.counters.rendezvous_refused +|= 1;
        self.push(.{ .send = .{
            .peer_id = source.id,
            .extension_id = source.remote_extension_id,
            .message = .{ .kind = .failed, .endpoint = endpoint, .code = @backingInt(code) },
        } });
    }

    fn connect(self: *Driver, relay_slot: *PeerSlot, endpoint: Endpoint, now_ms: u64) !void {
        if (wire.is_local(endpoint) and !wire.is_local(relay_slot.endpoint)) {
            self.counters.connect_ignored +|= 1;
            return;
        }
        if (self.find_peer_by_endpoint(endpoint) != null or self.is_self(endpoint)) {
            self.counters.connect_ignored +|= 1;
            return;
        }
        if (self.find_attempt(endpoint)) |attempt| {
            if (attempt.phase != .awaiting_connect or attempt.relay_id != relay_slot.id) {
                self.counters.connect_ignored +|= 1;
                return;
            }
            if (self.action_count == actions_max) return error.ActionQueueFull;
            attempt.phase = .dialing;
            self.emit_dial(attempt.*);
            return;
        }
        try self.connect_unsolicited(relay_slot, endpoint, now_ms);
    }

    fn connect_unsolicited(
        self: *Driver,
        relay_slot: *PeerSlot,
        endpoint: Endpoint,
        now_ms: u64,
    ) !void {
        if (!self.options.accept_unsolicited_connect) {
            self.counters.connect_ignored +|= 1;
            return;
        }
        if (self.action_count == actions_max) return error.ActionQueueFull;
        const attempt = self.free_attempt() orelse {
            self.counters.connect_rate_limited +|= 1;
            return;
        };
        if (!relay_slot.connects.admit(now_ms, connect_per_relay_max) or
            !self.connect_window.admit(now_ms, connect_global_max))
        {
            self.counters.connect_rate_limited +|= 1;
            return;
        }
        attempt.* = .{
            .phase = .dialing,
            .endpoint = endpoint,
            .relay_id = relay_slot.id,
            .deadline_ms = now_ms + attempt_timeout_ms,
            .role = .target,
        };
        self.emit_dial(attempt.*);
    }

    fn emit_dial(self: *Driver, attempt: Attempt) void {
        self.counters.dials +|= 1;
        self.push(.{ .dial = .{
            .endpoint = attempt.endpoint,
            .relay_id = attempt.relay_id,
            .deadline_ms = attempt.deadline_ms,
            .role = attempt.role,
        } });
    }

    fn refused(self: *Driver, relay_slot: *const PeerSlot, message: wire.Message) void {
        const attempt = self.find_attempt(message.endpoint) orelse return;
        if (attempt.phase != .awaiting_connect or attempt.relay_id != relay_slot.id) return;
        self.fail(attempt, message.error_code());
    }

    fn fail(self: *Driver, attempt: *Attempt, code: ?ErrorCode) void {
        const failure: Action.Failure = .{
            .endpoint = attempt.endpoint,
            .relay_id = attempt.relay_id,
            .code = code,
        };
        attempt.phase = .free;
        self.counters.failures +|= 1;
        if (self.action_count < actions_max) self.push(.{ .failed = failure });
    }

    fn expire(self: *Driver, now_ms: u64) void {
        for (&self.attempts) |*attempt| {
            if (attempt.phase == .free or now_ms < attempt.deadline_ms) continue;
            if (attempt.phase == .awaiting_connect) {
                self.fail(attempt, null);
            } else attempt.phase = .free;
        }
    }

    fn cancel_relay(self: *Driver, relay_id: u64) void {
        for (&self.attempts) |*attempt| {
            if (attempt.phase == .awaiting_connect and attempt.relay_id == relay_id)
                self.fail(attempt, .not_connected);
        }
    }

    fn release_dial(self: *Driver, endpoint: Endpoint) void {
        if (self.find_attempt(endpoint)) |attempt| {
            if (attempt.phase == .dialing) attempt.phase = .free;
        }
    }

    fn push(self: *Driver, action: Action) void {
        std.debug.assert(self.action_count < actions_max);
        const index = (@as(usize, self.action_head) + self.action_count) % actions_max;
        self.actions[index] = action;
        self.action_count += 1;
    }

    fn is_self(self: *const Driver, endpoint: Endpoint) bool {
        for (self.options.self_endpoints) |own| {
            if (own.eql(&endpoint)) return true;
        }
        return false;
    }

    fn find_peer(self: *Driver, peer_id: u64) ?*PeerSlot {
        for (&self.peers) |*slot| {
            if (slot.active and slot.id == peer_id) return slot;
        }
        return null;
    }

    fn find_peer_by_endpoint(self: *Driver, endpoint: Endpoint) ?*PeerSlot {
        for (&self.peers) |*slot| {
            if (slot.active and slot.endpoint.eql(&endpoint)) return slot;
        }
        return null;
    }

    fn find_introducer(self: *Driver, endpoint: Endpoint) ?*PeerSlot {
        for (self.introductions) |entry| {
            if (!entry.active or entry.flags & wire.pex_flag_holepunch == 0 or
                !entry.endpoint.eql(&endpoint)) continue;
            const relay_slot = self.find_peer(entry.relay_id) orelse continue;
            if (relay_slot.remote_extension_id != 0) return relay_slot;
        }
        return null;
    }

    fn find_attempt(self: *Driver, endpoint: Endpoint) ?*Attempt {
        for (&self.attempts) |*attempt| {
            if (attempt.phase != .free and attempt.endpoint.eql(&endpoint)) return attempt;
        }
        return null;
    }

    fn free_attempt(self: *Driver) ?*Attempt {
        for (&self.attempts) |*attempt| {
            if (attempt.phase == .free) return attempt;
        }
        return null;
    }
};

const testing = std.testing;

fn test_endpoint(text: []const u8) !Endpoint {
    return Endpoint.parseLiteral(text);
}

fn test_payload(message: wire.Message, output: *[wire.payload_bytes_max]u8) ![]const u8 {
    return wire.encode(message, output);
}

fn test_relay(options: Options) !*Driver {
    const relay_driver = try testing.allocator.create(Driver);
    relay_driver.init(options);
    try relay_driver.on_peer_connected(1, try test_endpoint("192.0.2.1:6881"));
    try relay_driver.on_extension_handshake(1, 9);
    try relay_driver.on_peer_connected(2, try test_endpoint("192.0.2.2:6882"));
    try relay_driver.on_extension_handshake(2, 7);
    return relay_driver;
}

fn test_rendezvous(relay_driver: *Driver, target: []const u8, now_ms: u64) !void {
    var bytes: [wire.payload_bytes_max]u8 = undefined;
    const message: wire.Message = .{ .kind = .rendezvous, .endpoint = try test_endpoint(target) };
    const payload = try test_payload(message, &bytes);
    try relay_driver.on_extension_message(1, payload, now_ms);
}

test "relay introduces connected supporting target to both sides" {
    const relay_driver = try test_relay(.{});
    defer testing.allocator.destroy(relay_driver);
    try test_rendezvous(relay_driver, "192.0.2.2:6882", 100);
    var sink: [4]Action = undefined;
    const actions = relay_driver.poll(&sink);
    try testing.expectEqual(@as(usize, 2), actions.len);
    try testing.expectEqual(@as(u64, 1), actions[0].send.peer_id);
    try testing.expectEqual(@as(u8, 9), actions[0].send.extension_id);
    try testing.expectEqual(wire.Kind.connect, actions[0].send.message.kind);
    try testing.expect(actions[0].send.message.endpoint.eql(&try test_endpoint("192.0.2.2:6882")));
    try testing.expectEqual(@as(u64, 2), actions[1].send.peer_id);
    try testing.expectEqual(@as(u8, 7), actions[1].send.extension_id);
    try testing.expect(actions[1].send.message.endpoint.eql(&try test_endpoint("192.0.2.1:6881")));
    var frame: [wire.frame_bytes_max]u8 = undefined;
    const encoded = try actions[1].encode_frame(&frame);
    const expected = [_]u8{ 0, 0, 0, 14, 20, 7, 1, 0, 192, 0, 2, 1, 0x1a, 0xe1, 0, 0, 0, 0 };
    try testing.expectEqualSlices(u8, &expected, encoded);
}

fn expect_refusal(relay_driver: *Driver, target: []const u8, code: ErrorCode) !void {
    try test_rendezvous(relay_driver, target, 100);
    var sink: [4]Action = undefined;
    const actions = relay_driver.poll(&sink);
    try testing.expectEqual(@as(usize, 1), actions.len);
    try testing.expectEqual(@as(u64, 1), actions[0].send.peer_id);
    try testing.expectEqual(wire.Kind.failed, actions[0].send.message.kind);
    try testing.expectEqual(code, actions[0].send.message.error_code().?);
    try testing.expect(actions[0].send.message.endpoint.eql(&try test_endpoint(target)));
}

test "relay refusals cover not connected no support no self and family mismatch" {
    const own = [_]Endpoint{try test_endpoint("192.0.2.3:6883")};
    const relay_driver = try test_relay(.{ .self_endpoints = &own });
    defer testing.allocator.destroy(relay_driver);
    try expect_refusal(relay_driver, "192.0.2.9:6889", .not_connected);
    try expect_refusal(relay_driver, "192.0.2.1:6881", .no_self);
    try expect_refusal(relay_driver, "192.0.2.3:6883", .no_self);
    try expect_refusal(relay_driver, "[2001:db8::2]:6882", .no_such_peer);
    try relay_driver.on_extension_handshake(2, 0);
    try expect_refusal(relay_driver, "192.0.2.2:6882", .no_support);
    try relay_driver.on_extension_handshake(2, null);
    try expect_refusal(relay_driver, "192.0.2.2:6882", .no_support);
}

test "relay ignores unsupported initiators bridging and rate limited floods" {
    const relay_driver = try test_relay(.{});
    defer testing.allocator.destroy(relay_driver);
    try relay_driver.on_peer_connected(3, try test_endpoint("10.0.0.3:6883"));
    try relay_driver.on_extension_handshake(3, 5);
    try test_rendezvous(relay_driver, "10.0.0.3:6883", 100);
    try testing.expectEqual(@as(usize, 0), relay_driver.pending_actions());
    try testing.expectEqual(@as(u64, 1), relay_driver.counters.rendezvous_bridging_ignored);
    try relay_driver.on_peer_connected(4, try test_endpoint("192.0.2.4:6884"));
    var bytes: [wire.payload_bytes_max]u8 = undefined;
    const payload = try test_payload(.{
        .kind = .rendezvous,
        .endpoint = try test_endpoint("192.0.2.2:6882"),
    }, &bytes);
    try relay_driver.on_extension_message(4, payload, 100);
    try testing.expectEqual(@as(usize, 0), relay_driver.pending_actions());
    var sink: [actions_max]Action = undefined;
    for (1..relay_per_peer_max) |_| try test_rendezvous(relay_driver, "192.0.2.2:6882", 200);
    try testing.expectEqual(@as(usize, 2 * (relay_per_peer_max - 1)), relay_driver.poll(&sink).len);
    try test_rendezvous(relay_driver, "192.0.2.2:6882", 300);
    try testing.expectEqual(@as(usize, 0), relay_driver.pending_actions());
    try testing.expectEqual(@as(u64, 1), relay_driver.counters.rendezvous_rate_limited);
    try test_rendezvous(relay_driver, "192.0.2.2:6882", 100 + window_ms);
    try testing.expectEqual(@as(usize, 2), relay_driver.poll(&sink).len);
    try testing.expectError(error.UnknownMessageType, relay_driver.on_extension_message(1, &.{
        9, 0, 192, 0, 2, 2, 0, 1,
    }, 100 + window_ms));
    try testing.expectError(error.UnknownPeer, relay_driver.on_extension_message(77, payload, 1));
}

fn test_initiator() !*Driver {
    const initiator = try testing.allocator.create(Driver);
    initiator.init(.{});
    try initiator.on_peer_connected(30, try test_endpoint("192.0.2.3:6883"));
    try initiator.on_extension_handshake(30, 4);
    return initiator;
}

test "initiator sends rendezvous only through holepunch capable PEX introducer" {
    const initiator = try test_initiator();
    defer testing.allocator.destroy(initiator);
    const target = try test_endpoint("192.0.2.2:6882");
    try initiator.on_pex_peer(30, target, wire.pex_flag_utp);
    try testing.expectEqual(Outcome.no_introducer, try initiator.on_connect_failed(target, 10));
    try initiator.on_pex_peer(30, target, wire.pex_flag_utp | wire.pex_flag_holepunch);
    try testing.expectEqual(Outcome.rendezvous_queued, try initiator.on_connect_failed(target, 10));
    try testing.expectEqual(Outcome.already_pending, try initiator.on_connect_failed(target, 11));
    var sink: [4]Action = undefined;
    const sent = initiator.poll(&sink);
    try testing.expectEqual(@as(usize, 1), sent.len);
    try testing.expectEqual(@as(u64, 30), sent[0].send.peer_id);
    try testing.expectEqual(@as(u8, 4), sent[0].send.extension_id);
    try testing.expectEqual(wire.Kind.rendezvous, sent[0].send.message.kind);
    var bytes: [wire.payload_bytes_max]u8 = undefined;
    const connect = try test_payload(.{ .kind = .connect, .endpoint = target }, &bytes);
    try initiator.on_extension_message(30, connect, 20);
    const dialed = initiator.poll(&sink);
    try testing.expectEqual(@as(usize, 1), dialed.len);
    try testing.expectEqual(Role.initiator, dialed[0].dial.role);
    try testing.expectEqual(@as(u64, 10 + attempt_timeout_ms), dialed[0].dial.deadline_ms);
    try initiator.on_extension_message(30, connect, 21);
    try testing.expectEqual(@as(usize, 0), initiator.pending_actions());
    try testing.expectEqual(Outcome.holepunch_failed, try initiator.on_connect_failed(target, 30));
    try testing.expectEqual(Outcome.rendezvous_queued, try initiator.on_connect_failed(target, 40));
}

test "initiator surfaces relay error timeout and relay disconnect exactly once" {
    const initiator = try test_initiator();
    defer testing.allocator.destroy(initiator);
    const target = try test_endpoint("192.0.2.2:6882");
    try initiator.on_pex_peer(30, target, wire.pex_flag_holepunch);
    var sink: [4]Action = undefined;
    _ = try initiator.on_connect_failed(target, 10);
    _ = initiator.poll(&sink);
    var bytes: [wire.payload_bytes_max]u8 = undefined;
    const failure = try test_payload(.{ .kind = .failed, .endpoint = target, .code = 3 }, &bytes);
    try initiator.on_extension_message(30, failure, 11);
    try initiator.on_extension_message(30, failure, 12);
    const refused = initiator.poll(&sink);
    try testing.expectEqual(@as(usize, 1), refused.len);
    try testing.expectEqual(ErrorCode.no_support, refused[0].failed.code.?);
    _ = try initiator.on_connect_failed(target, 20);
    initiator.tick(20 + attempt_timeout_ms);
    const expired = initiator.poll(&sink);
    try testing.expectEqual(@as(usize, 2), expired.len);
    try testing.expectEqual(@as(?ErrorCode, null), expired[1].failed.code);
    _ = try initiator.on_connect_failed(target, 30 + attempt_timeout_ms);
    initiator.on_peer_disconnected(30);
    const dropped = initiator.poll(&sink);
    try testing.expectEqual(@as(usize, 1), dropped.len);
    try testing.expectEqual(ErrorCode.not_connected, dropped[0].failed.code.?);
    try testing.expectEqual(Outcome.no_introducer, try initiator.on_connect_failed(target, 40));
}

test "target dials unsolicited connect but ignores duplicates local spoofing and floods" {
    const target_driver = try test_initiator();
    defer testing.allocator.destroy(target_driver);
    var bytes: [wire.payload_bytes_max]u8 = undefined;
    var sink: [actions_max]Action = undefined;
    const initiator = try test_endpoint("192.0.2.1:6881");
    const connect = try test_payload(.{ .kind = .connect, .endpoint = initiator }, &bytes);
    try target_driver.on_extension_message(30, connect, 5);
    const dialed = target_driver.poll(&sink);
    try testing.expectEqual(@as(usize, 1), dialed.len);
    try testing.expectEqual(Role.target, dialed[0].dial.role);
    try testing.expect(dialed[0].dial.endpoint.eql(&initiator));
    try target_driver.on_extension_message(30, connect, 6);
    try testing.expectEqual(@as(usize, 0), target_driver.pending_actions());
    try target_driver.on_peer_connected(40, initiator);
    try target_driver.on_extension_message(30, connect, 7);
    try testing.expectEqual(@as(usize, 0), target_driver.pending_actions());
    var local_bytes: [wire.payload_bytes_max]u8 = undefined;
    const spoof = try test_payload(.{
        .kind = .connect,
        .endpoint = try test_endpoint("127.0.0.1:22"),
    }, &local_bytes);
    try target_driver.on_extension_message(30, spoof, 8);
    try testing.expectEqual(@as(usize, 0), target_driver.pending_actions());
    for (0..attempts_max) |index| {
        var flood_bytes: [wire.payload_bytes_max]u8 = undefined;
        const flood = try test_payload(.{ .kind = .connect, .endpoint = .{ .ip4 = .{
            .bytes = .{ 198, 51, 100, @intCast(index + 1) },
            .port = 6881,
        } } }, &flood_bytes);
        try target_driver.on_extension_message(30, flood, 9);
    }
    try testing.expectEqual(@as(usize, connect_per_relay_max - 1), target_driver.poll(&sink).len);
    try testing.expect(target_driver.counters.connect_rate_limited > 0);
}

test "queued sends follow current mapping and drop after disconnect or withdrawal" {
    const relay_driver = try test_relay(.{});
    defer testing.allocator.destroy(relay_driver);
    try test_rendezvous(relay_driver, "192.0.2.2:6882", 100);
    try relay_driver.on_extension_handshake(1, 11);
    relay_driver.on_peer_disconnected(2);
    var sink: [4]Action = undefined;
    const actions = relay_driver.poll(&sink);
    try testing.expectEqual(@as(usize, 1), actions.len);
    try testing.expectEqual(@as(u8, 11), actions[0].send.extension_id);
    try testing.expectEqual(@as(u64, 1), relay_driver.counters.stale_sends);
    const endpoint = actions[0].send.message.endpoint;
    try testing.expectError(error.DuplicatePeer, relay_driver.on_peer_connected(1, endpoint));
}
