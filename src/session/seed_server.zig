const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const tcp_deadline = @import("../net/tcp_deadline.zig");
const tcp = @import("../net/tcp.zig");
const tcp_peer = @import("../net/tcp_peer.zig");
const ip_filter = @import("../net/ip_filter_controller.zig");
const mux = @import("../net/utp/multiplexer.zig");
const address_policy = @import("../net/utp/address.zig");
const peer_inbox = @import("peer_inbox.zig");
const incoming_tcp = @import("incoming_tcp.zig");
const incoming_routes = @import("incoming_routes.zig");
const utp = @import("../net/utp/stream.zig");
const seed_peers = @import("seed_peers.zig");
const seed_handoff = @import("seed_handoff.zig");
const seed_utp_relay = @import("seed_utp_relay.zig");
const proxy = @import("../net/proxy/root.zig");
const job_pool = @import("../io/job_pool.zig");

pub const active_connections_max = @import("seed_monitor.zig").active_connections_max;
pub const per_address_connections_max = 2;
pub const peers_capacity_max = @import("seed_monitor.zig").peers_capacity_max;

pub fn session_limit(session: anytype) !u8 {
    const Session = switch (@typeInfo(@TypeOf(session))) {
        .pointer => |pointer| pointer.child,
        else => @TypeOf(session),
    };
    if (!@hasField(Session, "options")) return active_connections_max;
    const options = session.options;
    if (!@hasField(@TypeOf(options), "peer_arena")) return active_connections_max;
    return seed_peers.active_limit(.{
        .peers_max = options.peers_max,
        .arena = options.peer_arena,
        .monitor_limit = if (options.monitor) |monitor| monitor.connection_limit else null,
    });
}

pub const UtpBind = struct {
    multiplexer: *mux.Multiplexer,
    address: Io.net.IpAddress,
    finish_us: ?u64,
    peer_filter: ?*ip_filter.Controller,
    relay_proxy: ?proxy.Config = null,
};

pub fn bind_utp(io: Io, options: UtpBind) !Server {
    in_place.assign_defaults(mux.Multiplexer, options.multiplexer);
    const filter = if (options.peer_filter) |value| mux.controller_filter(value) else null;
    const config = options.relay_proxy orelse {
        try options.multiplexer.start(io, .{
            .address = options.address,
            .finish_us = options.finish_us,
            .peer_filter = filter,
        });
        return .{ .transport = .{ .utp = options.multiplexer } };
    };
    const listener = try seed_utp_relay.Listener.open(io, options.multiplexer, .{
        .config = config,
        .finish_us = options.finish_us,
        .peer_filter = filter,
    });
    return .{ .transport = .{ .utp = options.multiplexer }, .relay = listener };
}

pub const UtpDial = struct {
    timeout: Io.Timeout,
    timeout_ms: u32,
    persistent: bool,
    relay: ?*mux.Multiplexer = null,
};

pub fn connect_utp(
    io: Io,
    address: Io.net.IpAddress,
    options: UtpDial,
    workspace: *utp.Workspace,
) !utp.Stream {
    const timestamp = options.timeout.toTimestamp(io) orelse return error.InvalidTimeout;
    const nanos = timestamp.raw.nanoseconds;
    if (nanos < 0 or nanos > @as(i96, std.math.maxInt(u64)) * 1000)
        return error.InvalidTimeout;
    const finish_us: u64 = @intCast(@divTrunc(nanos, 1000));
    var transport = if (options.relay) |multiplexer|
        try @import("swarm_utp_relay.zig").dial(io, multiplexer, .{
            .address = address,
            .timeout_ms = options.timeout_ms,
            .finish_us = finish_us,
        }, workspace)
    else
        try utp.Stream.connect(io, .{
            .address = address,
            .timeout_ms = options.timeout_ms,
            .finish_us = finish_us,
        }, workspace);
    transport.finish_us = if (options.persistent) null else finish_us;
    transport.operation_finish_us = null;
    transport.operation_timeout_ms = options.timeout_ms;
    transport.close_on_eof = true;
    transport.connection.defer_fin_ack = true;
    return transport;
}

pub const Connection = union(enum) {
    tcp: tcp_peer.Connection,
    routed_tcp: incoming_tcp.Accepted,
    utp: mux.Handle,
    outgoing: Io.net.IpAddress,
    handoff: *seed_handoff.Peer,

    pub fn remote_address(self: Connection, io: Io) ?Io.net.IpAddress {
        return switch (self) {
            .utp => |handle| handle.owner.remote_address(io, handle),
            .outgoing => |address| address,
            else => admission_address(self),
        };
    }

    pub fn close(self: Connection, io: Io) void {
        switch (self) {
            .tcp => |value| {
                var connection = value;
                connection.close(io);
            },
            .routed_tcp => |accepted| accepted.close(io),
            .utp => |handle| handle.owner.release(handle, io),
            .outgoing => {},
            .handoff => |peer| {
                peer.stats.disconnect(io, error.HandoffRefused);
                peer.close(io);
            },
        }
    }
};

pub const Server = struct {
    pub const RoutedTcp = struct {
        queue: *incoming_tcp.Queue,
        ticket: incoming_routes.Ticket,
        address: Io.net.IpAddress,
        listener: ?*@import("incoming_listener.zig").Listener = null,
    };
    transport: union(enum) {
        tcp: Io.net.Server,
        udp: Io.net.Socket,
        utp: *mux.Multiplexer,
        routed_tcp: RoutedTcp,
    },
    closed: bool = false,
    peer_filter: ?*ip_filter.Controller = null,
    relay: ?seed_utp_relay.Listener = null,

    pub fn bind(io: Io, transport: tcp.Transport, address_value: Io.net.IpAddress) !Server {
        try address_policy.validate_listen(address_value);
        return .{ .transport = switch (transport) {
            .tcp => .{ .tcp = try @import("../net/tcp_listener.zig").listen(io, .{
                .address = address_value,
            }) },
            .utp => .{ .udp = try address_value.bind(io, .{
                .mode = .dgram,
                .protocol = .udp,
                .ip6_only = if (address_value == .ip6) true else null,
            }) },
        } };
    }

    pub fn bind_relayed(io: Io, config: proxy.Config) !Server {
        const listener = try seed_utp_relay.Listener.associate(io, .{ .config = config });
        return .{ .transport = .{ .udp = listener.socket }, .relay = listener };
    }

    pub fn validate_peer_filter(self: *Server, filter: ?*ip_filter.Controller) !void {
        if (self.peer_filter != null and self.peer_filter != filter)
            return error.InvalidPeerFilter;
        switch (self.transport) {
            .tcp => {},
            .routed_tcp => |routed| {
                if (routed.listener) |listener| {
                    if (listener.peer_filter != filter) return error.InvalidPeerFilter;
                } else if (filter != null) return error.InvalidPeerFilter;
            },
            .udp => self.peer_filter = filter,
            .utp => if (self.peer_filter != filter) return error.InvalidPeerFilter,
        }
    }

    pub fn attach_utp(self: *Server, io: Io, multiplexer: *mux.Multiplexer) !void {
        if (self.closed) return error.InvalidTransportState;
        switch (self.transport) {
            .tcp, .routed_tcp => return error.InvalidTransportState,
            .utp => |existing| {
                if (existing != multiplexer) return error.InvalidTransportState;
            },
            .udp => |socket| {
                const filter = if (self.peer_filter) |value| mux.controller_filter(value) else null;
                if (self.relay) |*listener| {
                    try listener.start(io, multiplexer, .{ .peer_filter = filter });
                } else try multiplexer.start_bound_options(io, socket, .{ .peer_filter = filter });
                self.transport = .{ .utp = multiplexer };
            },
        }
    }

    pub fn address(self: *Server, io: Io) !Io.net.IpAddress {
        if (self.closed) return error.InvalidTransportState;
        if (self.relay) |*listener| return listener.external_address();
        return switch (self.transport) {
            .tcp => |server| server.socket.address,
            .udp => |socket| socket.address,
            .utp => |server| try server.address(io),
            .routed_tcp => |routed| routed.address,
        };
    }

    pub fn drain(self: *Server, io: Io) !void {
        if (self.closed) return error.InvalidTransportState;
        switch (self.transport) {
            .tcp, .udp, .routed_tcp => {},
            .utp => |server| try server.drain(io),
        }
    }

    pub fn stop(self: *Server, io: Io) !void {
        if (self.closed) return;
        self.closed = true;
        switch (self.transport) {
            .tcp => |*server| server.deinit(io),
            .udp => |socket| if (self.relay) |*listener| {
                listener.close(io);
                self.relay = null;
            } else socket.close(io),
            .utp => |server| {
                if (self.relay) |*listener| listener.close(io);
                self.relay = null;
                try server.stop(io);
            },
            .routed_tcp => |routed| if (routed.listener) |listener|
                listener.release(io, routed.ticket)
            else
                routed.queue.retire(io, routed.ticket),
        }
    }

    fn accept(self: *Server, io: Io, timeout: Io.Timeout) !Connection {
        if (self.closed) return error.InvalidTransportState;
        switch (self.transport) {
            .udp, .routed_tcp => return error.InvalidTransportState,
            .tcp => return self.accept_tcp(io, timeout),
            .utp => |server| while (true) {
                const end = if (timeout == .none)
                    Io.Clock.awake.now(io).nanoseconds + 25000000
                else
                    (timeout.toTimestamp(io) orelse return error.InvalidTimeout).raw.nanoseconds;
                if (end < 0 or end > @as(i96, std.math.maxInt(u64)) * 1000)
                    return error.InvalidTimeout;
                const handle = server.accept(io, @intCast(@divTrunc(end, 1000))) catch |err| {
                    if (err == error.Timeout and timeout == .none) continue;
                    return err;
                };
                return .{ .utp = handle };
            },
        }
    }
    fn accept_tcp(self: *Server, io: Io, timeout: Io.Timeout) !Connection {
        while (true) {
            const stream = self.accept_stream(io, timeout) catch |err| {
                switch (tcp_peer.accept_recovery(err)) {
                    .retry => continue,
                    .back_off => {
                        try io.sleep(.fromMilliseconds(tcp_peer.accept_back_off_ms), .awake);
                        continue;
                    },
                    .fatal => return err,
                }
            };
            const connection = tcp_peer.Connection.adopt(io, stream, .{
                .address = stream.socket.address,
                .peer_filter = self.peer_filter,
            }) catch |err| {
                if (tcp_peer.accept_recovery(err) == .retry) continue;
                return err;
            };
            return .{ .tcp = connection };
        }
    }

    fn accept_stream(self: *Server, io: Io, timeout: Io.Timeout) !Io.net.Stream {
        if (timeout == .none) return self.transport.tcp.accept(io);
        return tcp_deadline.accept(io, &self.transport.tcp, timeout);
    }
};

const PeerResult = struct { index: u8, failure: ?anyerror };
const Completion = union(enum) {
    accepted: anyerror!Connection,
    peer: PeerResult,
    wake: void,
    incoming_wake: void,
};
const Select = Io.Select(Completion);

pub const Served = enum { idle, finished };

pub fn serve(session: anytype, server: *Server, comptime operation: anytype) !void {
    var state: State(@TypeOf(session), operation) = undefined;
    try open(&state, session, server);
    defer close(&state);
    const served = try step(&state, null);
    std.debug.assert(served == .finished);
}

pub fn open(state: anytype, session: anytype, server: *Server) !void {
    state.* = .{
        .session = session,
        .server = server,
        .inbox = session.options.peer_inbox orelse
            if (session.options.live) |live| &live.peers else null,
        .limit = try session_limit(session),
    };
}

pub fn close(state: anytype) void {
    const io = state.session.io;
    if (state.inbox) |inbox| inbox.detach(io, state);
    if (state.server.transport == .routed_tcp)
        state.server.transport.routed_tcp.queue.detach(io, state);
}

pub fn step(state: anytype, entry: ?*job_pool.Entry) !Served {
    var completions: [peers_capacity_max + 3]Completion = undefined;
    var select = Select.init(state.session.io, &completions);
    state.bind(&select, entry);
    defer state.unbind();
    attach(state) catch |err| {
        cleanup(state);
        return err;
    };
    const served = serve_wakes(state) catch |err| {
        cleanup(state);
        return state.failure orelse err;
    };
    cleanup(state);
    state.unbind();
    if (state.failure) |failure| return failure;
    if (served == .idle) try rearm(state);
    return served;
}

fn attach(state: anytype) !void {
    if (state.attached) return;
    const io = state.session.io;
    const Attached = @TypeOf(state.*);
    if (state.inbox) |inbox| try inbox.attach(io, .{
        .context = state,
        .notify = Attached.notify,
    });
    if (state.server.transport == .routed_tcp) {
        const routed = state.server.transport.routed_tcp;
        try routed.queue.attach(io, routed.ticket, .{
            .context = state,
            .notify = Attached.notify_incoming,
        });
    }
    state.attached = true;
}

fn serve_wakes(state: anytype) !Served {
    if (state.entry != null) try acknowledge(state);
    return run(state);
}

fn acknowledge(state: anytype) !void {
    const io = state.session.io;
    if (state.server.transport == .routed_tcp)
        state.server.transport.routed_tcp.queue.acknowledge(io);
    if (state.inbox) |inbox| inbox.acknowledge(io, try inbox.current_revision(io));
}

fn rearm(state: anytype) !void {
    const io = state.session.io;
    const routed = state.server.transport.routed_tcp;
    try acknowledge(state);
    var pending = try routed.queue.pending_len(io, routed.ticket) != 0;
    if (state.inbox) |inbox|
        pending = pending or try inbox.current_revision(io) > state.revision;
    if (pending and live_limit(state) > 0) state.entry.?.wake(io);
}

pub fn State(comptime Session: type, comptime operation: anytype) type {
    return struct {
        const Self = @This();
        session: Session,
        server: *Server,
        select: ?*Select = null,
        entry: ?*job_pool.Entry = null,
        wake_mutex: Io.Mutex = .init,
        attached: bool = false,
        reclaimed: bool = false,
        handed: [peers_capacity_max]?*seed_handoff.Peer = @splat(null),
        inbox: ?*peer_inbox.Inbox = null,
        revision: u64 = 0,
        accepted: ?Connection = null,
        busy: [peers_capacity_max]bool = @splat(false),
        remotes: [peers_capacity_max]?Io.net.IpAddress = undefined,
        limit: u8 = active_connections_max,
        active: u8 = 0,
        count: u16 = 0,
        accepting: bool = false,
        failure: ?anyerror = null,
        mutex: Io.Mutex = .init,

        fn bind(self: *Self, select: *Select, entry: ?*job_pool.Entry) void {
            const io = self.session.io;
            self.wake_mutex.lockUncancelable(io);
            defer self.wake_mutex.unlock(io);
            self.select = select;
            self.entry = entry;
        }

        fn unbind(self: *Self) void {
            const io = self.session.io;
            self.wake_mutex.lockUncancelable(io);
            defer self.wake_mutex.unlock(io);
            self.select = null;
        }

        fn notify(context: *anyopaque, io: Io) void {
            const self: *Self = @ptrCast(@alignCast(context));
            self.deliver(io, .{ .wake = {} });
        }

        fn notify_incoming(context: *anyopaque, io: Io) void {
            const self: *Self = @ptrCast(@alignCast(context));
            self.deliver(io, .{ .incoming_wake = {} });
        }

        fn deliver(self: *Self, io: Io, completion: Completion) void {
            self.wake_mutex.lockUncancelable(io);
            defer self.wake_mutex.unlock(io);
            if (self.select) |select| {
                select.queue.putOneUncancelable(io, completion) catch {};
            } else if (self.entry) |entry| entry.wake(io);
        }

        fn reclaim(self: *Self) void {
            if (!@hasField(@TypeOf(self.session.options), "host")) return;
            const host = self.session.options.host orelse return;
            host.reclaim_memory(self.session.io);
        }

        fn release_handed(self: *Self, index: u8) void {
            const peer = self.handed[index] orelse return;
            self.handed[index] = null;
            if (!@hasField(Session, "handoff")) return;
            const stash = self.session.handoff orelse return;
            stash.release(self.session.io, peer);
            self.reclaim();
        }

        fn work(
            self: *Self,
            connection: Connection,
            index: u8,
            timeout: Io.Timeout,
        ) PeerResult {
            operation(self.session, connection, index, timeout) catch |err| {
                if (err != error.Canceled) {
                    self.mutex.lockUncancelable(self.session.io);
                    if (self.failure == null) self.failure = err;
                    self.mutex.unlock(self.session.io);
                }
                return .{ .index = index, .failure = err };
            };
            return .{ .index = index, .failure = null };
        }

        fn accept(session: Session, server: *Server) anyerror!Connection {
            return server.accept(session.io, if (session.options.persistent)
                .none
            else
                session.timeout);
        }
    };
}

fn duration_ms(milliseconds: u32) Io.Timeout {
    return .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(milliseconds) } };
}

fn run(self: anytype) !Served {
    while (true) {
        try self.session.io.checkCancel();
        if (self.server.transport == .routed_tcp) {
            const route = self.server.transport.routed_tcp;
            try route.queue.check(self.session.io, route.ticket);
        }
        const options = self.session.options;
        if (options.connections_limit == 0 or self.count < options.connections_limit)
            try admit_pending(self);
        if (!self.reclaimed) self.reclaim();
        self.reclaimed = true;
        const remaining = options.connections_limit == 0 or
            self.count < options.connections_limit;
        const routed = self.server.transport == .routed_tcp;
        if (!routed and remaining and self.active < live_limit(self) and
            !self.accepting and self.accepted == null)
        {
            try start(self, .accepted, @TypeOf(self.*).accept, .{ self.session, self.server });
            self.accepting = true;
        }
        if (self.active == 0 and (!remaining or (!routed and !self.accepting))) return .finished;
        if (routed and self.active == 0 and self.entry != null) return .idle;
        switch (try self.select.?.await()) {
            .accepted => |result| {
                self.accepting = false;
                self.accepted = try result;
            },
            .peer => |result| {
                self.busy[result.index] = false;
                self.active -= 1;
                self.release_handed(result.index);
                if (result.failure) |failure| return failure;
            },
            .wake => if (self.inbox) |inbox| {
                inbox.acknowledge(self.session.io, try inbox.current_revision(self.session.io));
            },
            .incoming_wake => self.server.transport.routed_tcp.queue.acknowledge(self.session.io),
        }
    }
}

fn live_limit(self: anytype) u8 {
    const options = self.session.options;
    if (!@hasField(@TypeOf(options), "live")) return self.limit;
    const live = options.live orelse return self.limit;
    return live.limits.connections_allowed(self.limit);
}

fn admit_handoffs(self: anytype) !void {
    const Session = @TypeOf(self.session);
    if (!@hasField(Session, "handoff")) return;
    const stash = self.session.handoff orelse return;
    while (self.active < live_limit(self)) {
        const options = self.session.options;
        if (options.connections_limit != 0 and self.count >= options.connections_limit) break;
        const peer = stash.take(self.session.io) orelse return;
        try admit(self, .{ .handoff = peer });
    }
    stash.close_stored(self.session.io);
}

fn admit_pending(self: anytype) !void {
    try admit_handoffs(self);
    const limit = live_limit(self);
    if (self.active >= limit) return expect_burst(self, limit);
    if (self.accepted) |connection| {
        self.accepted = null;
        try admit(self, connection);
    }
    if (self.server.transport == .routed_tcp) {
        const routed = self.server.transport.routed_tcp;
        while (self.active < limit) {
            const options = self.session.options;
            if (options.connections_limit != 0 and self.count >= options.connections_limit) return;
            const accepted = try routed.queue.take(self.session.io, routed.ticket) orelse break;
            try admit(self, .{ .routed_tcp = accepted });
        }
        try expect_burst(self, limit);
    }
    const inbox = self.inbox orelse return;
    while (self.active < limit) {
        const options = self.session.options;
        if (options.connections_limit != 0 and self.count >= options.connections_limit) return;
        const address = try inbox.next_since(self.session.io, &self.revision) orelse return;
        if (handed_over(self, address)) continue;
        try admit(self, .{ .outgoing = address });
    }
}

fn expect_burst(self: anytype, limit: u8) !void {
    if (self.server.transport != .routed_tcp) return;
    const routed = self.server.transport.routed_tcp;
    try routed.queue.expect_burst(self.session.io, routed.ticket, limit -| self.active);
}

fn handed_over(self: anytype, address: Io.net.IpAddress) bool {
    for (self.busy, self.handed) |busy, handed| {
        const peer = handed orelse continue;
        if (busy and peer.outgoing and peer.address.eql(&address)) return true;
    }
    return false;
}

fn peer_timeout(session: anytype) Io.Timeout {
    if (session.options.persistent) return duration_ms(session.options.peer_timeout_ms);
    return tcp.bounded_timeout(session.io, session.timeout, session.options.peer_timeout_ms);
}

fn admit(self: anytype, connection: Connection) !void {
    var admitted = false;
    var started = false;
    defer if (!started) {
        connection.close(self.session.io);
        if (admitted) {
            if (self.session.options.monitor) |monitor| monitor.disconnected();
        }
    };
    var index: ?u8 = null;
    for (self.busy[0..self.limit], 0..) |busy, candidate| {
        if (!busy) {
            index = @intCast(candidate);
            break;
        }
    }
    const slot = index orelse return error.ConnectionCapacityExceeded;
    const remote = admission_address(connection);
    if (remote) |address| if (address_saturated(self, address)) return;
    const timeout = peer_timeout(self.session);
    if (self.session.options.monitor) |monitor| {
        const counted = switch (connection) {
            .outgoing, .handoff => monitor.connected(),
            else => monitor.accepted(),
        };
        counted catch |err| switch (err) {
            error.ConnectionCapacityExceeded,
            error.CounterContention,
            error.CounterExhausted,
            => return,
        };
    }
    admitted = true;
    start(self, .peer, @TypeOf(self.*).work, .{ self, connection, slot, timeout }) catch |err| {
        if (err == error.Timeout) return;
        return err;
    };
    started = true;
    self.busy[slot] = true;
    self.remotes[slot] = remote;
    self.handed[slot] = if (connection == .handoff) connection.handoff else null;
    self.active += 1;
    if (self.session.options.connections_limit != 0) self.count += 1;
}

fn admission_address(connection: Connection) ?Io.net.IpAddress {
    return switch (connection) {
        .tcp => |value| value.stream.socket.address,
        .routed_tcp => |accepted| if (accepted.remote_override) |origin|
            origin.address orelse accepted.stream.socket.address
        else
            accepted.stream.socket.address,
        .utp, .outgoing, .handoff => null,
    };
}

fn address_saturated(self: anytype, address: Io.net.IpAddress) bool {
    if (@import("../tracker/ssrf.zig").local(address)) return false;
    var count: u8 = 0;
    for (self.busy[0..self.limit], self.remotes[0..self.limit]) |busy, remote| {
        if (!busy) continue;
        const known = remote orelse continue;
        if (same_host(known, address)) count += 1;
    }
    return count >= per_address_connections_max;
}

fn same_host(left: Io.net.IpAddress, right: Io.net.IpAddress) bool {
    return switch (left) {
        .ip4 => |value| right == .ip4 and std.mem.eql(u8, &value.bytes, &right.ip4.bytes),
        .ip6 => |value| right == .ip6 and std.mem.eql(u8, &value.bytes, &right.ip6.bytes),
    };
}

test "seed server: a TCP seed admits peers that dial before its first accept" {
    const io = testing_io;
    var server = try Server.bind(io, .tcp, .{ .ip4 = .loopback(0) });
    defer server.stop(io) catch {};
    const listening = try server.address(io);
    const timeout = duration_ms(2000);
    var dialed: [4]Io.net.Stream = undefined;
    var dialed_len: usize = 0;
    defer for (dialed[0..dialed_len]) |stream| stream.close(io);
    while (dialed_len < dialed.len) : (dialed_len += 1)
        dialed[dialed_len] = try tcp_deadline.connect(io, listening, timeout);
    for (0..dialed.len) |_| {
        const accepted = try server.accept_stream(io, timeout);
        accepted.close(io);
    }
}

test "seed server: one public address holds at most two slots while local peers are exempt" {
    const Slots = struct { busy: [4]bool, remotes: [4]?Io.net.IpAddress, limit: u8 };
    const public: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 203, 0, 113, 5 }, .port = 1 } };
    const other: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 203, 0, 113, 6 }, .port = 1 } };
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(1) };
    var slots: Slots = .{
        .busy = @splat(true),
        .remotes = .{ public, public, local, local },
        .limit = 4,
    };
    try std.testing.expect(address_saturated(&slots, .{ .ip4 = .{
        .bytes = public.ip4.bytes,
        .port = 9,
    } }));
    try std.testing.expect(!address_saturated(&slots, other));
    try std.testing.expect(!address_saturated(&slots, local));
    slots.busy[1] = false;
    try std.testing.expect(!address_saturated(&slots, public));
    slots.remotes[1] = null;
    slots.busy[1] = true;
    try std.testing.expect(!address_saturated(&slots, public));
}

fn start(
    self: anytype,
    comptime tag: std.meta.Tag(Completion),
    comptime function: anytype,
    args: anytype,
) !void {
    const timeout = peer_timeout(self.session).toDeadline(self.session.io);
    const finish = timeout.toTimestamp(self.session.io) orelse return error.InvalidTimeout;
    while (finish.clock.now(self.session.io).nanoseconds < finish.raw.nanoseconds) {
        const spawned = protected: {
            const previous = self.session.io.swapCancelProtection(.blocked);
            defer _ = self.session.io.swapCancelProtection(previous);
            break :protected self.select.?.concurrent(tag, function, args);
        };
        spawned catch |err| {
            if (err != error.ConcurrencyUnavailable) return err;
            try self.session.io.sleep(.fromMilliseconds(1), .awake);
            continue;
        };
        return;
    }
    return error.Timeout;
}

fn cleanup(self: anytype) void {
    while (self.select.?.cancel()) |completion| {
        switch (completion) {
            .accepted => |result| {
                if (result) |connection| connection.close(self.session.io) else |_| {}
            },
            .peer, .wake, .incoming_wake => {},
        }
    }
    if (self.accepted) |connection| connection.close(self.session.io);
    self.accepted = null;
}

const TestGate = struct {
    ready: Io.Event = .unset,
    release: Io.Event = .unset,
};

const TestSession = struct { io: Io, gate: *TestGate };

fn test_operation(session: TestSession, _: Connection, index: u8, _: Io.Timeout) !void {
    if (index == 0) return session.gate.release.wait(session.io);
    session.gate.ready.set(session.io);
    session.io.sleep(.fromSeconds(5), .awake) catch |err| {
        if (err == error.Canceled) return error.NoSpaceLeft;
        return err;
    };
    return error.TestUnexpectedResult;
}

test "seed server: final join preserves a late fatal after another peer succeeds" {
    const io = testing_io;
    var gate: TestGate = .{};
    const Session = State(TestSession, test_operation);
    var completions: [active_connections_max + 1]Completion = undefined;
    var select = Select.init(io, &completions);
    var state = Session{
        .session = .{ .io = io, .gate = &gate },
        .server = undefined,
        .select = &select,
    };
    defer cleanup(&state);
    for (0..active_connections_max) |index| {
        try select.concurrent(.peer, Session.work, .{
            &state, @as(Connection, undefined), @as(u8, @intCast(index)), duration_ms(1000),
        });
    }
    try gate.ready.wait(io);
    gate.release.set(io);
    const result = (try select.await()).peer;
    try std.testing.expectEqual(@as(u8, 0), result.index);
    try std.testing.expect(result.failure == null);
    cleanup(&state);
    try std.testing.expectEqual(error.NoSpaceLeft, state.failure.?);
}

test "seed server: persistent operations renew duration while finite peers retain both bounds" {
    const io = testing_io;
    const Options = struct { persistent: bool, peer_timeout_ms: u32 };
    const Session = struct { io: Io, options: Options, timeout: Io.Timeout };
    var session: Session = .{
        .io = io,
        .options = .{ .persistent = true, .peer_timeout_ms = 100 },
        .timeout = duration_ms(1000).toDeadline(io),
    };
    const persistent = peer_timeout(session);
    try std.testing.expect(persistent == .duration);
    try std.testing.expectEqual(@as(i96, 100000000), persistent.duration.raw.nanoseconds);
    session.options.persistent = false;
    const short = peer_timeout(session).toTimestamp(io).?;
    const global = session.timeout.toTimestamp(io).?;
    try std.testing.expect(short.raw.nanoseconds < global.raw.nanoseconds);
    session.options.peer_timeout_ms = 2000;
    try std.testing.expectEqual(
        global.raw.nanoseconds,
        peer_timeout(session).deadline.raw.nanoseconds,
    );
}

test "seed server: prebound UDP survives failed attachment and transfers one socket" {
    const io = testing_io;
    var server = try Server.bind(io, .utp, .{ .ip4 = .loopback(0) });
    defer server.stop(io) catch {};
    const address_value = try server.address(io);
    const multiplexer = try std.testing.allocator.create(mux.Multiplexer);
    defer std.testing.allocator.destroy(multiplexer);
    in_place.assign_defaults(@TypeOf(multiplexer.*), multiplexer);
    try std.testing.expectError(error.InvalidTimeout, multiplexer.start_bound(
        io,
        server.transport.udp,
        0,
    ));
    try std.testing.expect(server.transport == .udp);
    try std.testing.expect((try server.address(io)).eql(&address_value));
    const socket = server.transport.udp;
    try socket.sendTimeout(io, &address_value, "alive", duration_ms(1000));
    var bytes: [16]u8 = undefined;
    const received = try socket.receiveTimeout(io, &bytes, duration_ms(1000));
    try std.testing.expectEqualStrings("alive", received.data);
    var vtable = io.vtable.*;
    vtable.concurrent = Io.failing.vtable.concurrent;
    const exhausted: Io = .{ .userdata = io.userdata, .vtable = &vtable };
    try std.testing.expectError(
        error.ConcurrencyUnavailable,
        server.attach_utp(exhausted, multiplexer),
    );
    try std.testing.expect(server.transport == .udp);
    try std.testing.expect(multiplexer.socket == null and multiplexer.task == null);
    try socket.sendTimeout(io, &address_value, "retained", duration_ms(1000));
    const retained = try socket.receiveTimeout(io, &bytes, duration_ms(1000));
    try std.testing.expectEqualStrings("retained", retained.data);
    try server.attach_utp(io, multiplexer);
    try std.testing.expect(server.transport == .utp);
    try std.testing.expect((try server.address(io)).eql(&address_value));
    try server.attach_utp(io, multiplexer);
    try server.stop(io);
    const rebound = try address_value.bind(io, .{ .mode = .dgram, .protocol = .udp });
    rebound.close(io);
}

test "seed server: prebound sockets close after metadata failure without an attached worker" {
    const io = testing_io;
    for ([_]tcp.Transport{ .tcp, .utp }) |transport| {
        var server = try Server.bind(io, transport, .{ .ip4 = .loopback(0) });
        defer server.stop(io) catch {};
        const address_value = try server.address(io);
        try std.testing.expect(address_value.getPort() != 0);
        try server.stop(io);
        if (transport == .tcp) {
            var rebound = try address_value.listen(io, .{});
            rebound.deinit(io);
        } else {
            const rebound = try address_value.bind(io, .{ .mode = .dgram, .protocol = .udp });
            rebound.close(io);
        }
    }
}

const WakeCancelSession = struct {
    io: Io,
    timeout: Io.Timeout,
    ready: *Io.Event,
    options: struct {
        persistent: bool = true,
        peer_timeout_ms: u32 = 1000,
        connections_limit: u16 = 0,
        monitor: ?*@import("seed_monitor.zig").Monitor = null,
        live: ?*@import("stream.zig").Live,
        peer_inbox: ?*peer_inbox.Inbox = null,
    },
};

fn wake_cancel_operation(
    session: WakeCancelSession,
    connection: Connection,
    _: u8,
    _: Io.Timeout,
) !void {
    connection.close(session.io);
    session.ready.set(session.io);
}

fn wake_cancel_serve(session: WakeCancelSession, server: *Server) !void {
    try serve(session, server, wake_cancel_operation);
}

test "seed server cancellation: completion racing with cancellation keeps the request" {
    const io = testing_io;
    for (0..1000) |_| {
        var server = try Server.bind(io, .tcp, .{ .ip4 = .loopback(0) });
        defer server.stop(io) catch {};
        var live: @import("stream.zig").Live = .{};
        var live_inboxes: @import("stream.zig").InboxRecords = .{};
        live.bind_inboxes(&live_inboxes);
        var ready: Io.Event = .unset;
        var future = try io.concurrent(wake_cancel_serve, .{ WakeCancelSession{
            .io = io,
            .timeout = duration_ms(1000),
            .ready = &ready,
            .options = .{ .live = &live },
        }, &server });
        defer _ = future.cancel(io) catch {};
        try live.peers.push(io, .{ .ip4 = .loopback(1) });
        try ready.wait(io);
        try std.testing.expectError(error.Canceled, future.cancel(io));
    }
}

test "seed server: a full engine connection budget refuses one peer and keeps serving" {
    const io = testing_io;
    const seed_monitor = @import("seed_monitor.zig");
    var budget: seed_monitor.SessionBudget = .{};
    budget.set_limit(1);
    var monitor: seed_monitor.Monitor = .{ .session = &budget };
    var other_torrent: seed_monitor.Monitor = .{ .session = &budget };
    try other_torrent.connected();
    var ready: Io.Event = .unset;
    const Session = State(WakeCancelSession, wake_cancel_operation);
    var completions: [active_connections_max + 1]Completion = undefined;
    var select = Select.init(io, &completions);
    var state = Session{
        .session = .{
            .io = io,
            .timeout = duration_ms(1000),
            .ready = &ready,
            .options = .{ .live = null, .monitor = &monitor },
        },
        .server = undefined,
        .select = &select,
    };
    defer cleanup(&state);
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(1) };
    try admit(&state, .{ .outgoing = address });
    try std.testing.expectEqual(@as(u8, 0), state.active);
    try std.testing.expectEqual(@as(u32, 0), monitor.snapshot().active_connections);
    other_torrent.disconnected();
    try admit(&state, .{ .outgoing = address });
    try std.testing.expectEqual(@as(u8, 1), state.active);
    try ready.wait(io);
    try std.testing.expect((try select.await()).peer.failure == null);
}

fn blocked_routed_operation(
    session: WakeCancelSession,
    connection: Connection,
    index: u8,
    _: Io.Timeout,
) !void {
    defer connection.close(session.io);
    if (index == active_connections_max - 1) session.ready.set(session.io);
    try session.io.sleep(.fromSeconds(5), .awake);
}

fn blocked_routed_serve(session: WakeCancelSession, server: *Server) !void {
    try serve(session, server, blocked_routed_operation);
}

test "seed server routed TCP: retirement cancels full active capacity and closes owned sockets" {
    const io = testing_io;
    var listener = try Server.bind(io, .tcp, .{ .ip4 = .loopback(0) });
    defer listener.stop(io) catch {};
    const address_value = try listener.address(io);
    const ticket: incoming_routes.Ticket = .{ .index = 0, .generation = 1, .handle = 1 };
    var queue: incoming_tcp.Queue = .{};
    try queue.activate(io, ticket);
    var server: Server = .{ .transport = .{ .routed_tcp = .{
        .queue = &queue,
        .ticket = ticket,
        .address = address_value,
    } } };
    defer server.stop(io) catch {};
    const handshake = @import("../peer/handshake.zig");
    var bytes: [handshake.handshake_bytes_len]u8 = undefined;
    _ = try handshake.encode_handshake(.{ .info_hash = @splat(1), .peer_id = @splat(2) }, &bytes);
    var clients: [active_connections_max]Io.net.Stream = undefined;
    var initialized: usize = 0;
    defer for (clients[0..initialized]) |stream| stream.close(io);
    for (&clients) |*client| {
        client.* = try tcp_deadline.connect(io, address_value, duration_ms(1000));
        initialized += 1;
        const stream = try listener.accept(io, duration_ms(1000));
        errdefer stream.close(io);
        try queue.offer(io, ticket, .{
            .stream = stream.tcp.stream,
            .filter_lease = stream.tcp.filter_lease,
            .prefix = bytes[0..handshake.prefix_bytes_len].*,
        });
    }
    var ready: Io.Event = .unset;
    var task = try io.concurrent(blocked_routed_serve, .{ WakeCancelSession{
        .io = io,
        .timeout = duration_ms(1000),
        .ready = &ready,
        .options = .{ .live = null },
    }, &server });
    defer _ = task.cancel(io) catch {};
    try ready.wait(io);
    try server.stop(io);
    try std.testing.expectError(error.InvalidIncomingRoute, task.await(io));
    var received: [1]u8 = undefined;
    for (clients) |client| {
        const channel: tcp.Channel = .{
            .network = .{ .io = io, .stream = client, .timeout = duration_ms(1000) },
            .frame = &received,
            .layout = .{ .piece_count = 1, .piece_length_bytes = 1, .last_piece_length_bytes = 1 },
        };
        try std.testing.expectEqual(@as(usize, 0), try channel.read_some(&received, .none));
    }
}

test "seed server IP filter: denied remote closes before handshake and acceptance remains bounded" {
    const io = testing_io;
    const filter = try std.testing.allocator.create(ip_filter.Controller);
    defer std.testing.allocator.destroy(filter);
    in_place.assign_defaults(@TypeOf(filter.*), filter);
    _ = try filter.ban_peer(io, .{ .ip4 = .loopback(0) });
    var server = try Server.bind(io, .tcp, .{ .ip4 = .loopback(0) });
    defer server.stop(io) catch {};
    server.peer_filter = filter;
    const address_value = try server.address(io);
    var pending = try io.concurrent(Server.accept, .{
        &server, io, duration_ms(200).toDeadline(io),
    });
    defer if (pending.cancel(io)) |connection| connection.close(io) else |_| {};
    const client = try tcp_deadline.connect(io, address_value, duration_ms(1000));
    defer client.close(io);
    var bytes: [1]u8 = undefined;
    const channel: tcp.Channel = .{
        .network = .{ .io = io, .stream = client, .timeout = duration_ms(1000) },
        .frame = &bytes,
        .layout = .{ .piece_count = 0, .piece_length_bytes = 1, .last_piece_length_bytes = 0 },
    };
    try std.testing.expectEqual(@as(usize, 0), try channel.read_some(&bytes, .none));
    try std.testing.expectError(error.Timeout, pending.await(io));
    try std.testing.expectEqual(@as(u32, 0), filter.snapshot(io).tcp_connections);
    try std.testing.expect((try server.address(io)).eql(&address_value));
}

test "seed server IP filter: uTP multiplexer drops a denied SYN before acceptance" {
    const io = testing_io;
    const filter = try std.testing.allocator.create(ip_filter.Controller);
    defer std.testing.allocator.destroy(filter);
    in_place.assign_defaults(@TypeOf(filter.*), filter);
    _ = try filter.ban_peer(io, .{ .ip4 = .loopback(0) });
    const multiplexer = try std.testing.allocator.create(mux.Multiplexer);
    defer std.testing.allocator.destroy(multiplexer);
    in_place.assign_defaults(@TypeOf(multiplexer.*), multiplexer);
    const workspace = try std.testing.allocator.create(utp.Workspace);
    defer std.testing.allocator.destroy(workspace);
    var server = try Server.bind(io, .utp, .{ .ip4 = .loopback(0) });
    defer server.stop(io) catch {};
    try server.validate_peer_filter(filter);
    try server.attach_utp(io, multiplexer);
    try std.testing.expectError(error.InvalidPeerFilter, server.validate_peer_filter(null));
    const address_value = try server.address(io);
    if (connect_utp(io, address_value, .{
        .timeout = duration_ms(400).toDeadline(io),
        .timeout_ms = 400,
        .persistent = false,
    }, workspace)) |connected| {
        var stream = connected;
        stream.deinit();
        return error.TestUnexpectedResult;
    } else |_| {}
    try std.testing.expect(multiplexer.snapshot(io).filtered_peers >= 1);
}
