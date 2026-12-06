const std = @import("std");
const rtc = @import("connection.zig");
const stream = @import("stream.zig");
const transport = @import("transport.zig");
const turn = @import("../turn/client.zig");
const Io = std.Io;

pub const datagrams_max = 8388608;
pub const ignored_max = 65536;
pub const unreachable_max = 65536;
pub const sends_per_advance_max = 8;
pub const receive_slice_ms = 25;
pub const relay_controls_per_advance_max = 4;
pub const relay_output_bytes = 2048;

pub const Impairment = struct {
    drop_every: u32 = 0,
    hold_every: u32 = 0,
    direct_blocked: bool = false,

    pub fn active(self: Impairment) bool {
        return self.drop_every != 0 or self.hold_every != 0 or self.direct_blocked;
    }
};

pub const Relay = struct {
    client: *turn.Client,
    socket: u8,
};

pub const Driver = struct {
    io: Io,
    socket: Io.net.Socket,
    connection: *rtc.Connection,
    impairment: Impairment = .{},
    relay: ?Relay = null,
    relay_output: [relay_output_bytes]u8 = undefined,
    relayed_sent: u32 = 0,
    relayed_received: u32 = 0,
    incoming: [65508]u8 = undefined,
    outgoing: [rtc.datagram_bytes_max]u8 = undefined,
    held: [rtc.datagram_bytes_max]u8 = undefined,
    held_destination: Io.net.IpAddress = undefined,
    held_length: u16 = 0,
    held_age: u8 = 0,
    sequence: u32 = 0,
    sent: u32 = 0,
    received: u32 = 0,
    ignored: u32 = 0,
    dropped: u32 = 0,
    reordered: u32 = 0,
    unreachable_sends: u32 = 0,

    pub fn interface(self: *Driver) stream.Driver {
        return .{ .context = self, .progress = progress };
    }

    pub fn advance(self: *Driver, timeout: Io.Timeout) !void {
        if (timeout != .deadline) return error.RtcDeadlineRequired;
        const end = timeout.deadline;
        if (end.clock != .awake) return error.RtcClockUnsupported;
        try self.require_time(end);
        try self.send_relay_controls(timeout);
        try self.send_pending(timeout);
        try self.release_aged(timeout);
        try self.receive_one(end);
    }

    pub fn send_close(self: *Driver, timeout: Io.Timeout) !void {
        const action = try self.connection.transport.close(self.now_ms(), &self.outgoing);
        if (self.relay_socket(action.local_socket)) {
            const relay = self.relay.?;
            const outer = try relay.client.send(.{
                .peer = action.destination,
                .bytes = action.bytes,
                .now_ms = self.now_ms(),
            }, &self.relay_output);
            try self.socket.sendTimeout(self.io, &outer.destination, outer.bytes, timeout);
        } else {
            try self.socket.sendTimeout(self.io, &action.destination, action.bytes, timeout);
        }
        self.sent += 1;
    }

    pub fn relay_selected(self: *const Driver) bool {
        const relay = self.relay orelse return false;
        const agent = &self.connection.transport.ice;
        const index = agent.selected orelse return false;
        return agent.local_socket(agent.pairs[index].local) == relay.socket;
    }

    fn relay_socket(self: *const Driver, local_socket: u8) bool {
        const relay = self.relay orelse return false;
        return relay.socket == local_socket;
    }

    fn send_relay_controls(self: *Driver, timeout: Io.Timeout) !void {
        const relay = self.relay orelse return;
        for (0..relay_controls_per_advance_max) |_| {
            const control = relay.client.poll(self.now_ms(), &self.relay_output) catch |err| {
                if (self.relay_selected()) return err;
                return;
            } orelse return;
            try self.socket.sendTimeout(self.io, &control.destination, control.bytes, timeout);
            self.sent += 1;
        }
    }

    fn send_relayed(
        self: *Driver,
        action: transport.Datagram,
        timeout: Io.Timeout,
    ) !void {
        const relay = self.relay.?;
        const outer = relay.client.send(.{
            .peer = action.destination,
            .bytes = action.bytes,
            .now_ms = self.now_ms(),
        }, &self.relay_output) catch |err| {
            if (relay.client.failure != null and self.relay_selected()) return err;
            if (self.unreachable_sends == unreachable_max) return error.RtcUnreachableBudget;
            self.unreachable_sends += 1;
            return;
        };
        try self.transmit(outer.destination, outer.bytes, timeout);
        self.relayed_sent += 1;
    }

    fn send_pending(self: *Driver, timeout: Io.Timeout) !void {
        const end = timeout.deadline;
        for (0..sends_per_advance_max) |_| {
            const action = try self.connection.poll(self.now_ms(), &self.outgoing) orelse break;
            const relayed = self.relay_socket(action.local_socket);
            if (action.local_socket != 0 and !relayed) return error.RtcSocketUnsupported;
            if (self.sent == datagrams_max) return error.RtcDatagramBudget;
            try self.require_time(end);
            var send_timeout = timeout;
            if (action.send_before_ms) |expiry| {
                if (self.now_ms() >= expiry) return error.IceConsentExpired;
                const consent_ns = @as(i96, expiry) * std.time.ns_per_ms;
                if (consent_ns < end.raw.nanoseconds) send_timeout = .{ .deadline = .{
                    .clock = .awake,
                    .raw = .fromNanoseconds(consent_ns),
                } };
            }
            if (relayed) {
                try self.send_relayed(action, send_timeout);
                continue;
            }
            if (self.impairment.direct_blocked) {
                self.dropped += 1;
                continue;
            }
            self.transmit(action.destination, action.bytes, send_timeout) catch |err| {
                if (action.protocol != .stun or !unreachable_error(err)) return err;
                if (self.unreachable_sends == unreachable_max) return error.RtcUnreachableBudget;
                self.unreachable_sends += 1;
            };
        }
    }

    fn transmit(
        self: *Driver,
        destination: Io.net.IpAddress,
        bytes: []const u8,
        timeout: Io.Timeout,
    ) !void {
        self.sequence +%= 1;
        const rules = self.impairment;
        if (rules.drop_every != 0 and self.sequence % rules.drop_every == 0) {
            self.dropped += 1;
            return;
        }
        const hold = rules.hold_every != 0 and self.sequence % rules.hold_every == 0;
        if (hold and self.held_length == 0 and bytes.len <= self.held.len) {
            @memcpy(self.held[0..bytes.len], bytes);
            self.held_length = @intCast(bytes.len);
            self.held_destination = destination;
            self.held_age = 0;
            return;
        }
        try self.socket.sendTimeout(self.io, &destination, bytes, timeout);
        self.sent += 1;
        if (self.held_length != 0) try self.release_held(timeout);
    }

    fn release_aged(self: *Driver, timeout: Io.Timeout) !void {
        if (self.held_length == 0) return;
        if (self.held_age == 0) {
            self.held_age = 1;
            return;
        }
        try self.release_held(timeout);
    }

    fn release_held(self: *Driver, timeout: Io.Timeout) !void {
        const bytes = self.held[0..self.held_length];
        self.held_length = 0;
        try self.socket.sendTimeout(self.io, &self.held_destination, bytes, timeout);
        self.sent += 1;
        self.reordered += 1;
    }

    fn receive_one(self: *Driver, end: Io.Clock.Timestamp) !void {
        const now = Io.Clock.awake.now(self.io);
        const slice = now.addDuration(.fromMilliseconds(receive_slice_ms));
        const receive_end: Io.Clock.Timestamp = .{
            .clock = .awake,
            .raw = if (slice.nanoseconds < end.raw.nanoseconds) slice else end.raw,
        };
        const packet = self.socket.receiveTimeout(
            self.io,
            &self.incoming,
            .{ .deadline = receive_end },
        ) catch |err| {
            if (err == error.Timeout) return;
            return err;
        };
        if (self.received == datagrams_max) return error.RtcDatagramBudget;
        self.received += 1;
        if (packet.flags.trunc) return self.ignore();
        if (self.relay) |relay| {
            if (relay.client.server.eql(&packet.from)) return self.receive_relayed(packet.data);
        }
        if (self.impairment.direct_blocked) {
            self.dropped += 1;
            return;
        }
        try self.deliver(0, packet.from, packet.data);
    }

    fn receive_relayed(self: *Driver, bytes: []const u8) !void {
        const relay = self.relay.?;
        const data = relay.client.receive(.{
            .source = relay.client.server,
            .bytes = bytes,
            .now_ms = self.now_ms(),
        }) catch |err| {
            if (relay.client.failure != null and self.relay_selected()) return err;
            return self.ignore();
        } orelse return;
        self.relayed_received += 1;
        try self.deliver(relay.socket, data.peer, data.bytes);
    }

    fn deliver(
        self: *Driver,
        local_socket: u8,
        from: Io.net.IpAddress,
        bytes: []const u8,
    ) !void {
        self.connection.receive(.{
            .local_socket = local_socket,
            .from = from,
            .bytes = bytes,
            .now_ms = self.now_ms(),
        }) catch |err| {
            if (self.connection.failure != null) return err;
            return self.ignore();
        };
    }

    fn unreachable_error(err: anyerror) bool {
        return switch (err) {
            error.NetworkUnreachable,
            error.HostUnreachable,
            error.NetworkDown,
            error.ConnectionRefused,
            error.PortUnreachable,
            error.AddressFamilyUnsupported,
            error.AccessDenied,
            error.Unexpected,
            => true,
            else => false,
        };
    }

    fn ignore(self: *Driver) !void {
        if (self.ignored == ignored_max) return error.RtcInvalidDatagramBudget;
        self.ignored += 1;
    }

    fn require_time(self: *Driver, end: Io.Clock.Timestamp) !void {
        try self.io.checkCancel();
        if (Io.Clock.awake.now(self.io).nanoseconds >= end.raw.nanoseconds)
            return error.Timeout;
    }

    fn now_ms(self: *Driver) u64 {
        return @intCast(@max(0, Io.Clock.awake.now(self.io).toMilliseconds()));
    }

    fn progress(context: *anyopaque, timeout: Io.Timeout) !void {
        const self: *Driver = @ptrCast(@alignCast(context));
        return self.advance(timeout);
    }
};
