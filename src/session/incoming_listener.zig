const std = @import("std");
const builtin = @import("builtin");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const tcp = @import("../net/tcp.zig");
const handshake = @import("../peer/handshake.zig");
const routes = @import("incoming_routes.zig");
const incoming = @import("incoming_tcp.zig");
const peer = @import("../net/tcp_peer.zig");
const mse = @import("../net/mse/root.zig");
const relay_origins = @import("relay_origins.zig");
const ssl_torrents = @import("ssl_torrents.zig");
const ip_filter_controller = @import("../net/ip_filter_controller.zig");
const socket_options = @import("../net/socket_options.zig");
const stream_abort = @import("../net/stream_abort.zig");
const alerts = @import("alerts.zig");

pub const readers_max = 32;
pub const encryption_slots_max = ip_filter_controller.tcp_connections_max;
const encryption_slots_standalone = 16;
const kernel_backlog = 128;
const handshake_grace_ms_default = 1000;
pub const Binding = struct { owner: *Listener, handle: u32 };
pub const Route = struct {
    queue: *incoming.Queue,
    ticket: routes.Ticket,
    address: Io.net.IpAddress,
};
pub const Snapshot = struct {
    address: ?Io.net.IpAddress = null,
    accepted: u64 = 0,
    dispatched: u64 = 0,
    rejected: u64 = 0,
    failure: ?anyerror = null,
};

pub const PeerConfig = struct {
    handshake_timeout_ms: u32,
    socket: socket_options.Options = .{},
};

pub const Listener = struct {
    mutex: Io.Mutex = .init,
    registry: routes.Registry = .{},
    queues_inline: [routes.routes_max]incoming.Queue = @splat(.{}),
    queues_attached: []incoming.Queue = &.{},
    server: ?Io.net.Server = null,
    future: ?Io.Future(void) = null,
    wake_select: ?*Select = null,
    stop_requested: std.atomic.Value(bool) = .init(false),
    status: Snapshot = .{},
    handshake_timeout_ms: u32 = 1000,
    socket: socket_options.Options = .{},
    peer_filter: ?*ip_filter_controller.Controller = null,
    origins: ?*relay_origins.Table = null,
    ssl: ?*ssl_torrents.Service = null,
    encryption: mse.policy.Settings = .{},
    relayed_only: bool = false,
    alert_queue: ?*alerts.Queue = null,
    handshake_grace_ms: u32 = handshake_grace_ms_default,
    encryption_slots_inline: [encryption_slots_standalone]mse.duplex.Slot = @splat(.{}),
    encryption_slots_attached: []mse.duplex.Slot = &.{},
    encryption_slots_limit: std.atomic.Value(u32) = .init(encryption_slots_max),

    pub fn configure_peers(self: *Listener, io: Io, options: PeerConfig) !void {
        if (options.handshake_timeout_ms == 0 or options.handshake_timeout_ms > 60000)
            return error.InvalidTimeout;
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        @atomicStore(u32, &self.handshake_timeout_ms, options.handshake_timeout_ms, .release);
        self.socket = options.socket;
    }

    pub fn start(self: *Listener, io: Io, options: struct {
        address: Io.net.IpAddress,
        handshake_timeout_ms: u32 = 1000,
        peer_filter: ?*ip_filter_controller.Controller = null,
        origins: ?*relay_origins.Table = null,
        ssl: ?*ssl_torrents.Service = null,
        encryption: mse.policy.Settings = .{},
        relayed_only: bool = false,
    }) !Snapshot {
        try @import("../net/utp/address.zig").validate_listen(options.address);
        if (options.handshake_timeout_ms == 0 or options.handshake_timeout_ms > 60000)
            return error.InvalidTimeout;
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        if (self.server != null or self.future != null) return error.EngineBusy;
        self.server = try @import("../net/tcp_listener.zig").listen(io, .{
            .address = options.address,
            .kernel_backlog = kernel_backlog,
        });
        errdefer {
            self.server.?.deinit(io);
            self.server = null;
        }
        @atomicStore(u32, &self.handshake_timeout_ms, options.handshake_timeout_ms, .release);
        self.peer_filter = options.peer_filter;
        self.origins = options.origins;
        self.ssl = options.ssl;
        self.encryption = options.encryption;
        self.relayed_only = options.relayed_only;
        self.stop_requested.store(false, .release);
        self.status = .{ .address = self.server.?.socket.address };
        self.future = io.concurrent(run, .{ self, io }) catch |err| {
            self.status = .{};
            return err;
        };
        return self.status;
    }

    pub fn local_address(self: *Listener, io: Io) ?Io.net.IpAddress {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const server = self.server orelse return null;
        return server.socket.address;
    }

    pub fn advertise(self: *Listener, io: Io, address: Io.net.IpAddress) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.server == null) return;
        self.status.address = address;
    }

    pub fn snapshot(self: *Listener, io: Io) Snapshot {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return self.status;
    }

    pub const Storage = struct {
        entries: []routes.Entry,
        queues: []incoming.Queue,
        pending: []incoming.Accepted,
        encryption_slots: []mse.duplex.Slot,
    };

    pub fn attach(self: *Listener, storage: Storage) void {
        std.debug.assert(storage.entries.len == storage.queues.len);
        std.debug.assert(self.server == null and self.future == null);
        std.debug.assert(storage.pending.len == storage.queues.len * incoming.burst_max);
        for (storage.queues, 0..) |*queue, index| {
            in_place.assign_defaults(incoming.Queue, queue);
            const first = index * incoming.burst_max;
            queue.pending_attached = storage.pending[first..][0..incoming.burst_max];
        }
        self.registry.attach(storage.entries);
        self.queues_attached = storage.queues;
        self.encryption_slots_attached = storage.encryption_slots;
    }

    pub fn limit_encrypted(self: *Listener, connections_limit: u32) void {
        self.encryption_slots_limit.store(connections_limit +| readers_max, .release);
    }

    fn encryption_slots(self: *Listener) []mse.duplex.Slot {
        if (self.encryption_slots_attached.len == 0) return &self.encryption_slots_inline;
        const limit = self.encryption_slots_limit.load(.acquire);
        return self.encryption_slots_attached[0..@min(limit, self.encryption_slots_attached.len)];
    }

    fn queues(self: *Listener) []incoming.Queue {
        if (self.queues_attached.len != 0) return self.queues_attached;
        return &self.queues_inline;
    }

    pub fn acquire(self: *Listener, io: Io, registration: routes.Registration) !Route {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        const address = self.status.address orelse return error.InvalidTransportState;
        if (self.status.failure) |failure| return failure;
        if (!registration.ready) return error.InvalidIncomingRoute;
        for (self.registry.view()) |entry|
            if (entry.handle == registration.handle) return error.EngineBusy;
        const ticket = try self.registry.register(registration);
        const queue = &self.queues()[ticket.index];
        queue.activate(io, ticket) catch |err| {
            _ = self.registry.remove(registration.handle);
            return err;
        };
        return .{ .queue = queue, .ticket = ticket, .address = address };
    }

    pub fn release(self: *Listener, io: Io, ticket: routes.Ticket) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (!self.registry.current(ticket)) return;
        _ = self.registry.remove(ticket.handle);
        self.queues()[ticket.index].retire(io, ticket);
    }

    pub fn stop(self: *Listener, io: Io) void {
        self.mutex.lockUncancelable(io);
        self.stop_requested.store(true, .release);
        if (self.wake_select) |select|
            select.queue.putOneUncancelable(io, .{ .stop = {} }) catch {};
        self.mutex.unlock(io);
        if (self.future) |*future| future.cancel(io);
        self.future = null;
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.retire_routes(io);
        if (self.server) |*server| server.deinit(io);
        self.server = null;
        self.status.address = null;
    }

    fn retire_routes(self: *Listener, io: Io) void {
        const all = self.queues();
        for (self.registry.view(), 0..) |entry, index| {
            if (entry.handle == 0) continue;
            all[index].retire(io, .{
                .index = @intCast(index),
                .generation = entry.generation,
                .handle = entry.handle,
            });
        }
        self.registry.clear();
    }

    fn run(self: *Listener, io: Io) void {
        var completions: [completions_max]Completion = undefined;
        var select = Select.init(io, &completions);
        var state: State = .{ .owner = self, .io = io, .select = &select };
        self.mutex.lockUncancelable(io);
        self.wake_select = &select;
        self.mutex.unlock(io);
        defer {
            self.mutex.lockUncancelable(io);
            self.wake_select = null;
            self.mutex.unlock(io);
        }
        defer state.cleanup();
        state.run() catch |err| {
            if (err == error.Canceled) return;
            self.mutex.lockUncancelable(io);
            self.status.failure = err;
            self.retire_routes(io);
            self.mutex.unlock(io);
        };
    }

    fn resolve_origin(
        self: *Listener,
        io: Io,
        connection: *peer.Connection,
    ) !?relay_origins.Origin {
        const table = self.origins orelse return null;
        const origin = table.lookup(io, connection.stream.socket.address) orelse return null;
        const address = origin.address orelse return origin;
        if (self.peer_filter) |filter| {
            if (connection.filter_lease) |lease| lease.release();
            connection.filter_lease = null;
            connection.filter_lease = filter.register_tcp(io, .{
                .stream = connection.stream,
                .peer_address = address,
            }) catch |err| {
                table.record_refusal(io);
                return err;
            };
        }
        connection.stream.socket.address = address;
        return origin;
    }

    fn dispatch(self: *Listener, io: Io, input: struct {
        accepted: incoming.Accepted,
        generation: u64,
    }) !void {
        const prefix = try handshake.decode_prefix(&input.accepted.prefix);
        if (self.ssl) |service| {
            const required = service.required_hash(io, prefix.info_hash);
            if (!relay_origins.admits_ssl_peer(input.accepted.remote_override, required))
                return error.SslPeerRequired;
        }
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        const ticket = self.registry.lookup(prefix.info_hash) orelse
            return error.InvalidIncomingRoute;
        if (ticket.generation > input.generation) return error.InvalidIncomingRoute;
        try self.queues()[ticket.index].offer(io, ticket, input.accepted);
        self.status.dispatched +|= 1;
    }
};

const Prefixed = struct {
    prefix: [handshake.prefix_bytes_len]u8,
    encryption: ?*mse.duplex.Slot = null,

    fn clear(self: *Prefixed) void {
        if (self.encryption) |slot| slot.release();
        self.encryption = null;
    }
};
const PrefixResult = struct { index: u8, prefixed: anyerror!Prefixed };
const Admission = struct { connection: peer.Connection, generation: u64 };
const Pending = struct {
    admission: Admission,
    sequence: u64,
    started_ms: i64 = 0,
    evicted: bool = false,
};
const Completion = union(enum) {
    accepted: anyerror!Admission,
    prefix: PrefixResult,
    grace: void,
    stop: void,
};
const completions_max = readers_max + 3;
const Select = Io.Select(Completion);

const State = struct {
    owner: *Listener,
    io: Io,
    select: *Select,
    pending: [readers_max]?Pending = @splat(null),
    parked: ?Admission = null,
    sequence_next: u64 = 0,
    accepting: bool = false,
    grace_running: bool = false,

    fn run(self: *State) !void {
        while (true) {
            try self.io.checkCancel();
            if (self.owner.stop_requested.load(.acquire)) return;
            if (self.parked) |admitted| if (self.free_index()) |index| {
                self.parked = null;
                try self.start_reader(index, admitted);
            };
            if (!self.accepting and self.parked == null) {
                try self.select.concurrent(.accepted, accept, .{ self.owner, self.io });
                self.accepting = true;
            }
            switch (try self.select.await()) {
                .accepted => |result| {
                    self.accepting = false;
                    const admitted = try result;
                    if (self.free_index()) |index| {
                        try self.start_reader(index, admitted);
                    } else {
                        self.parked = admitted;
                        self.make_room();
                    }
                },
                .grace => {
                    self.grace_running = false;
                    if (self.parked != null) self.make_room();
                },
                .prefix => |result| try self.finish_prefix(result),
                .stop => return,
            }
        }
    }

    fn start_reader(self: *State, index: u8, admitted: Admission) !void {
        self.pending[index] = .{
            .admission = admitted,
            .sequence = self.sequence_next,
            .started_ms = now_ms(self.io),
        };
        self.sequence_next += 1;
        try self.select.concurrent(.prefix, read_prefix, .{
            self.io, self.owner, admitted.connection, index,
        });
    }

    fn make_room(self: *State) void {
        const victim = &self.pending[self.oldest_pending() orelse return].?;
        const grace_ms: i64 = self.owner.handshake_grace_ms;
        const age_ms = now_ms(self.io) - victim.started_ms;
        if (age_ms >= grace_ms) return self.evict(victim);
        if (self.grace_running) return;
        self.select.concurrent(.grace, wait_grace, .{ self.io, grace_ms - age_ms }) catch
            return self.evict(victim);
        self.grace_running = true;
    }

    fn evict(self: *State, victim: *Pending) void {
        victim.evicted = true;
        stream_abort.abort(self.io, victim.admission.connection.stream) catch {};
    }

    fn oldest_pending(self: *const State) ?u8 {
        var oldest: ?u8 = null;
        for (self.pending, 0..) |pending, index| {
            const candidate = pending orelse continue;
            if (candidate.evicted) return null;
            if (oldest) |current| {
                if (self.pending[current].?.sequence < candidate.sequence) continue;
            }
            oldest = @intCast(index);
        }
        return oldest;
    }

    fn finish_prefix(self: *State, result: PrefixResult) !void {
        const pending = self.pending[result.index].?;
        var admitted = pending.admission;
        var transferred = false;
        defer {
            if (!transferred) admitted.connection.close(self.io);
            self.pending[result.index] = null;
        }
        var prefixed = result.prefixed catch |err| {
            if (err == error.Canceled) return err;
            self.reject();
            return;
        };
        errdefer prefixed.clear();
        if (pending.evicted) {
            prefixed.clear();
            self.reject();
            return;
        }
        const origin = self.owner.resolve_origin(self.io, &admitted.connection) catch {
            prefixed.clear();
            self.reject();
            return;
        };
        if (origin == null and self.owner.relayed_only) {
            prefixed.clear();
            self.reject();
            return;
        }
        self.owner.dispatch(self.io, .{
            .accepted = .{
                .stream = admitted.connection.stream,
                .prefix = prefixed.prefix,
                .filter_lease = admitted.connection.filter_lease,
                .encryption = prefixed.encryption,
                .remote_override = origin,
            },
            .generation = admitted.generation,
        }) catch |err| {
            prefixed.clear();
            if (err == error.Canceled) return err;
            self.reject();
            return;
        };
        transferred = true;
    }

    fn reject(self: *State) void {
        self.owner.mutex.lockUncancelable(self.io);
        self.owner.status.rejected +|= 1;
        self.owner.mutex.unlock(self.io);
    }

    fn free_index(self: *const State) ?u8 {
        for (self.pending, 0..) |pending, index|
            if (pending == null) return @intCast(index);
        return null;
    }

    fn cleanup(self: *State) void {
        while (self.select.cancel()) |completion| switch (completion) {
            .accepted => |result| if (result) |admitted| {
                var connection = admitted.connection;
                connection.close(self.io);
            } else |_| {},
            .prefix => |result| if (result.prefixed) |value| {
                var prefixed = value;
                prefixed.clear();
            } else |_| {},
            .grace, .stop => {},
        };
        for (self.pending) |pending| if (pending) |entry| {
            var connection = entry.admission.connection;
            connection.close(self.io);
        };
        if (self.parked) |admitted| {
            var connection = admitted.connection;
            connection.close(self.io);
        }
        self.parked = null;
    }
};

fn now_ms(io: Io) i64 {
    return Io.Clock.awake.now(io).toMilliseconds();
}

fn wait_grace(io: Io, duration_ms: i64) void {
    io.sleep(.fromMilliseconds(duration_ms), .awake) catch {};
}

fn accept(listener: *Listener, io: Io) anyerror!Admission {
    while (true) {
        const stream = listener.server.?.accept(io) catch |err| switch (peer.accept_recovery(err)) {
            .retry => continue,
            .back_off => {
                try io.sleep(.fromMilliseconds(peer.accept_back_off_ms), .awake);
                continue;
            },
            .fatal => return err,
        };
        listener.mutex.lockUncancelable(io);
        listener.status.accepted +|= 1;
        const generation = listener.registry.generation;
        const socket = listener.socket;
        const queue = listener.alert_queue;
        listener.mutex.unlock(io);
        if (queue) |target| target.post(io, .{
            .kind = .incoming_connection,
            .payload = .{ .peer = .{ .endpoint = stream.socket.address, .incoming = true } },
        });
        _ = socket_options.apply_stream(stream, stream.socket.address, socket);
        const connection = peer.Connection.adopt(io, stream, .{
            .address = stream.socket.address,
            .peer_filter = listener.peer_filter,
        }) catch |err| {
            if (peer.accept_recovery(err) != .retry) return err;
            listener.mutex.lockUncancelable(io);
            listener.status.rejected +|= 1;
            listener.mutex.unlock(io);
            continue;
        };
        return .{ .connection = connection, .generation = generation };
    }
}

fn read_prefix(io: Io, listener: *Listener, connection: peer.Connection, index: u8) PrefixResult {
    return .{ .index = index, .prefixed = read_prefixed(io, listener, connection) };
}

fn read_prefixed(io: Io, listener: *Listener, connection: peer.Connection) !Prefixed {
    const timeout = (Io.Timeout{ .duration = .{
        .clock = .awake,
        .raw = .fromMilliseconds(@atomicLoad(u32, &listener.handshake_timeout_ms, .acquire)),
    } }).toDeadline(io);
    const channel: tcp.Channel = .{
        .network = .{ .io = io, .stream = connection.stream, .timeout = timeout },
        .ip_filter_lease = connection.filter_lease,
        .frame = &.{},
        .layout = .{ .piece_count = 0, .piece_length_bytes = 1, .last_piece_length_bytes = 0 },
    };
    var detect: [mse.socket.detect_bytes_len]u8 = undefined;
    try channel.read_all(&detect);
    const attempt = mse.socket.classify(&detect);
    if (!mse.policy.accepts_incoming(listener.encryption, attempt)) return switch (attempt) {
        .plaintext_handshake => error.EncryptionRequired,
        .encrypted_handshake => error.EncryptionDisabled,
    };
    if (attempt == .encrypted_handshake) return read_encrypted_prefix(listener, channel, &detect);
    var result: Prefixed = .{ .prefix = undefined };
    @memcpy(result.prefix[0..detect.len], &detect);
    try channel.read_all(result.prefix[detect.len..]);
    _ = try handshake.decode_prefix(&result.prefix);
    return result;
}

fn read_encrypted_prefix(
    listener: *Listener,
    raw: tcp.Channel,
    detect: *const [mse.socket.detect_bytes_len]u8,
) !Prefixed {
    const network = raw.network.?;
    const slot = mse.duplex.acquire(listener.encryption_slots()) orelse
        return error.ConnectionCapacityExceeded;
    var result: Prefixed = .{ .prefix = undefined, .encryption = slot };
    errdefer result.clear();
    var lookup: SkeyLookup = .{ .listener = listener, .io = network.io };
    try mse.socket.respond(network.io, network.stream, .{
        .prefix = detect,
        .resolver = .{ .context = &lookup, .resolve = SkeyLookup.resolve },
        .level = listener.encryption.allowed_level,
        .prefer_rc4 = listener.encryption.prefer_rc4,
        .timeout = network.timeout,
    }, &slot.duplex);
    var channel = raw;
    channel.encryption = &slot.duplex;
    try channel.read_all(&result.prefix);
    const decoded = try handshake.decode_prefix(&result.prefix);
    if (!std.mem.eql(u8, &decoded.info_hash, &slot.duplex.info_hash))
        return error.InfoHashMismatch;
    return result;
}

const SkeyLookup = struct {
    listener: *Listener,
    io: Io,

    fn resolve(context: *anyopaque, route: [20]u8) anyerror![20]u8 {
        const self: *SkeyLookup = @ptrCast(@alignCast(context));
        try self.listener.mutex.lock(self.io);
        defer self.listener.mutex.unlock(self.io);
        return self.listener.registry.lookup_obfuscated(route) orelse error.UnknownTorrent;
    }
};

fn test_channel(io: Io, stream: Io.net.Stream) tcp.Channel {
    return .{
        .network = .{ .io = io, .stream = stream, .timeout = .{ .duration = .{
            .clock = .awake,
            .raw = .fromMilliseconds(10000),
        } } },
        .frame = &.{},
        .layout = .{ .piece_count = 0, .piece_length_bytes = 1, .last_piece_length_bytes = 0 },
    };
}

fn test_connect(io: Io, address: Io.net.IpAddress) !Io.net.Stream {
    return @import("../net/tcp_deadline.zig").connect(io, address, .{ .duration = .{
        .clock = .awake,
        .raw = .fromMilliseconds(10000),
    } });
}

fn wait_accepted(listener: *Listener, io: Io, count: u64) !void {
    for (0..10000) |_| {
        if (listener.snapshot(io).accepted >= count) return;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    return error.Timeout;
}

fn wait_route(route: Route, io: Io) !incoming.Accepted {
    for (0..10000) |_| {
        if (try route.queue.take(io, route.ticket)) |accepted| return accepted;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    return error.Timeout;
}

test "incoming listener: partial handshake before owner reuse cannot reach its replacement" {
    const io = testing_io;
    var listener: Listener = undefined;
    in_place.assign_defaults(Listener, &listener);
    const status = try listener.start(io, .{ .address = .{ .ip4 = .loopback(0) } });
    defer listener.stop(io);
    const hash: [20]u8 = @splat(1);
    const first = try listener.acquire(io, .{ .handle = 1, .hashes = &.{hash} });
    const stale = try test_connect(io, status.address.?);
    defer stale.close(io);
    var bytes: [handshake.handshake_bytes_len]u8 = undefined;
    _ = try handshake.encode_handshake(.{ .info_hash = hash, .peer_id = @splat(2) }, &bytes);
    try test_channel(io, stale).write_all(bytes[0..20]);
    try wait_accepted(&listener, io, 1);
    listener.release(io, first.ticket);
    const replacement = try listener.acquire(io, .{ .handle = 2, .hashes = &.{hash} });
    try test_channel(io, stale).write_all(bytes[20..handshake.prefix_bytes_len]);
    var received: [1]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 0), try test_channel(io, stale).read_some(
        &received,
        .none,
    ));
    try std.testing.expect((try replacement.queue.take(io, replacement.ticket)) == null);
    const fresh = try test_connect(io, status.address.?);
    defer fresh.close(io);
    try test_channel(io, fresh).write_all(&bytes);
    const accepted = try wait_route(replacement, io);
    defer accepted.close(io);
    try std.testing.expectEqualSlices(u8, bytes[0..handshake.prefix_bytes_len], &accepted.prefix);
    var peer_id: [20]u8 = undefined;
    try test_channel(io, accepted.stream).read_all(&peer_id);
    try std.testing.expectEqualSlices(u8, &(@as([20]u8, @splat(2))), &peer_id);
    listener.release(io, first.ticket);
    try replacement.queue.check(io, replacement.ticket);
}

test "incoming listener: incomplete handshakes expire without blocking another valid owner" {
    const io = testing_io;
    var listener: Listener = undefined;
    in_place.assign_defaults(Listener, &listener);
    const status = try listener.start(io, .{
        .address = .{ .ip4 = .loopback(0) },
        .handshake_timeout_ms = 30,
    });
    defer listener.stop(io);
    const hash: [20]u8 = @splat(1);
    const route = try listener.acquire(io, .{ .handle = 1, .hashes = &.{hash} });
    const slow = try test_connect(io, status.address.?);
    defer slow.close(io);
    try test_channel(io, slow).write_all("\x13");
    try wait_accepted(&listener, io, 1);
    const fresh = try test_connect(io, status.address.?);
    defer fresh.close(io);
    var bytes: [handshake.handshake_bytes_len]u8 = undefined;
    _ = try handshake.encode_handshake(.{ .info_hash = hash, .peer_id = @splat(3) }, &bytes);
    try test_channel(io, fresh).write_all(&bytes);
    const accepted = try wait_route(route, io);
    defer accepted.close(io);
    var received: [1]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 0), try test_channel(io, slow).read_some(
        &received,
        .none,
    ));
    try wait_rejected(&listener, io, 1);
    try std.testing.expectEqual(@as(u64, 1), listener.snapshot(io).rejected);
}

test "incoming listener: silent connections filling every reader cannot block a valid owner" {
    const io = testing_io;
    var listener: Listener = undefined;
    in_place.assign_defaults(Listener, &listener);
    listener.handshake_grace_ms = 50;
    const status = try listener.start(io, .{
        .address = .{ .ip4 = .loopback(0) },
        .handshake_timeout_ms = 60000,
    });
    defer listener.stop(io);
    const hash: [20]u8 = @splat(1);
    const route = try listener.acquire(io, .{ .handle = 1, .hashes = &.{hash} });
    var silent: [readers_max]Io.net.Stream = undefined;
    for (&silent, 0..) |*stream, index| {
        stream.* = try test_connect(io, status.address.?);
        try wait_accepted(&listener, io, index + 1);
    }
    defer for (silent) |stream| stream.close(io);
    const fresh = try test_connect(io, status.address.?);
    defer fresh.close(io);
    var bytes: [handshake.handshake_bytes_len]u8 = undefined;
    _ = try handshake.encode_handshake(.{ .info_hash = hash, .peer_id = @splat(3) }, &bytes);
    try test_channel(io, fresh).write_all(&bytes);
    const accepted = try wait_route(route, io);
    defer accepted.close(io);
    try expect_evicted(io, silent[0]);
    try wait_rejected(&listener, io, 1);
    try std.testing.expectEqual(@as(u64, 1), listener.snapshot(io).rejected);
}

fn expect_evicted(io: Io, stream: Io.net.Stream) !void {
    var received: [1]u8 = undefined;
    const count = test_channel(io, stream).read_some(&received, .none) catch |err| {
        if (builtin.os.tag == .windows and err == error.ConnectionResetByPeer) return;
        return err;
    };
    try std.testing.expectEqual(@as(usize, 0), count);
}

test "incoming listener: denied remote is closed before any handshake prefix" {
    const io = testing_io;
    const controller = try std.testing.allocator.create(
        @import("../net/ip_filter_controller.zig").Controller,
    );
    defer std.testing.allocator.destroy(controller);
    in_place.assign_defaults(@TypeOf(controller.*), controller);
    _ = try controller.ban_peer(io, .{ .ip4 = .loopback(0) });
    var listener: Listener = undefined;
    in_place.assign_defaults(Listener, &listener);
    const status = try listener.start(io, .{
        .address = .{ .ip4 = .loopback(0) },
        .peer_filter = controller,
    });
    defer listener.stop(io);
    const client = try test_connect(io, status.address.?);
    defer client.close(io);
    var byte: [1]u8 = undefined;
    try std.testing.expectEqual(
        @as(usize, 0),
        try test_channel(io, client).read_some(&byte, .none),
    );
    try wait_rejected(&listener, io, 1);
    try std.testing.expectEqual(@as(u64, 1), listener.snapshot(io).rejected);
    try std.testing.expect(listener.snapshot(io).failure == null);
    try std.testing.expectEqual(@as(u32, 0), controller.snapshot(io).tcp_connections);
}

test "incoming listener: active prefix read retains a lease until banned reader has joined" {
    const io = testing_io;
    const controller = try std.testing.allocator.create(
        @import("../net/ip_filter_controller.zig").Controller,
    );
    defer std.testing.allocator.destroy(controller);
    in_place.assign_defaults(@TypeOf(controller.*), controller);
    var listener: Listener = undefined;
    in_place.assign_defaults(Listener, &listener);
    const status = try listener.start(io, .{
        .address = .{ .ip4 = .loopback(0) },
        .peer_filter = controller,
    });
    defer listener.stop(io);
    const client = try test_connect(io, status.address.?);
    defer client.close(io);
    try test_channel(io, client).write_all("\x13");
    var registered = false;
    for (0..1000) |_| {
        if (controller.snapshot(io).tcp_connections == 1) {
            registered = true;
            break;
        }
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    try std.testing.expect(registered);
    _ = try controller.ban_peer(io, .{ .ip4 = .loopback(0) });
    listener.stop(io);
    try std.testing.expectEqual(@as(u32, 0), controller.snapshot(io).tcp_connections);
    try std.testing.expectEqual(@as(u64, 1), controller.snapshot(io).tcp_shutdown_attempts);
}

test "incoming listener: cancellation at dispatch lock propagates and releases pending ownership" {
    const io = testing_io;
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    const client = try test_connect(io, server.socket.address);
    defer client.close(io);
    const accepted = try @import("../net/tcp_deadline.zig").accept(io, &server, .{
        .duration = .{ .clock = .awake, .raw = .fromMilliseconds(1000) },
    });
    var bytes: [handshake.handshake_bytes_len]u8 = undefined;
    _ = try handshake.encode_handshake(.{
        .info_hash = @splat(1),
        .peer_id = @splat(2),
    }, &bytes);
    var listener: Listener = undefined;
    in_place.assign_defaults(Listener, &listener);
    var completions: [readers_max + 1]Completion = undefined;
    var select = Select.init(io, &completions);
    var state: State = .{ .owner = &listener, .io = io, .select = &select };
    state.pending[0] = .{
        .admission = .{ .connection = .{ .stream = accepted }, .generation = 1 },
        .sequence = 0,
    };
    defer if (state.pending[0]) |pending| {
        var connection = pending.admission.connection;
        connection.close(io);
    };
    listener.mutex.lockUncancelable(io);
    defer listener.mutex.unlock(io);
    var task = try io.concurrent(State.finish_prefix, .{ &state, PrefixResult{
        .index = 0,
        .prefixed = Prefixed{ .prefix = bytes[0..handshake.prefix_bytes_len].* },
    } });
    defer _ = task.cancel(io) catch {};
    try std.testing.expectError(error.Canceled, task.cancel(io));
    try std.testing.expect(state.pending[0] == null);
}

fn wait_rejected(listener: *Listener, io: Io, count: u64) !void {
    for (0..10000) |_| {
        if (listener.snapshot(io).rejected >= count) return;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    return error.Timeout;
}

const encrypted_settings: mse.policy.Settings = .{
    .out_policy = .forced,
    .in_policy = .enabled,
    .allowed_level = .rc4,
};

fn open_encrypted(
    io: Io,
    address: Io.net.IpAddress,
    info_hash: [20]u8,
    state: *mse.duplex.Duplex,
) !peer.Connection {
    return peer.Connection.open(io, .{
        .address = address,
        .timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(10) } },
        .encryption = .{ .settings = encrypted_settings, .info_hash = info_hash, .state = state },
    });
}

fn encrypted_channel(
    io: Io,
    stream: Io.net.Stream,
    encryption: ?*mse.duplex.Duplex,
) tcp.Channel {
    var channel = test_channel(io, stream);
    channel.encryption = encryption;
    return channel;
}

test "incoming listener: MSE SKEY lookup routes a hybrid identity among several torrents" {
    const io = testing_io;
    var listener: Listener = undefined;
    in_place.assign_defaults(Listener, &listener);
    const status = try listener.start(io, .{
        .address = .{ .ip4 = .loopback(0) },
        .handshake_timeout_ms = 10000,
        .encryption = encrypted_settings,
    });
    defer listener.stop(io);
    const first = try listener.acquire(io, .{ .handle = 1, .hashes = &.{@splat(1)} });
    const second = try listener.acquire(io, .{ .handle = 2, .hashes = &.{ @splat(2), @splat(3) } });
    const target: [20]u8 = @splat(3);
    var state: mse.duplex.Duplex = undefined;
    var client = try open_encrypted(io, status.address.?, target, &state);
    defer client.close(io);
    const outgoing = encrypted_channel(io, client.stream, client.channel_encryption());
    var bytes: [handshake.handshake_bytes_len]u8 = undefined;
    try outgoing.write_all(try handshake.encode_handshake(.{
        .info_hash = target,
        .peer_id = @splat(8),
    }, &bytes));
    var accepted = try wait_route(second, io);
    defer accepted.close(io);
    try std.testing.expect((try first.queue.take(io, first.ticket)) == null);
    try std.testing.expectEqual(mse.policy.Mode.rc4, accepted.channel_encryption().?.mode);
    try std.testing.expectEqualSlices(u8, &target, accepted.prefix[28..48]);
    const incoming_channel = encrypted_channel(io, accepted.stream, accepted.channel_encryption());
    var peer_id: [20]u8 = undefined;
    try incoming_channel.read_all(&peer_id);
    try std.testing.expectEqualSlices(u8, &@as([20]u8, @splat(8)), &peer_id);
    try incoming_channel.write_all("encrypted reply");
    var reply: [15]u8 = undefined;
    try outgoing.read_all(&reply);
    try std.testing.expectEqualStrings("encrypted reply", &reply);
}

test "incoming listener: incoming policies reject the disallowed handshake family" {
    const io = testing_io;
    const hash: [20]u8 = @splat(1);
    var bytes: [handshake.handshake_bytes_len]u8 = undefined;
    _ = try handshake.encode_handshake(.{ .info_hash = hash, .peer_id = @splat(2) }, &bytes);
    var plaintext_only: Listener = undefined;
    in_place.assign_defaults(Listener, &plaintext_only);
    const plain_status = try plaintext_only.start(io, .{ .address = .{ .ip4 = .loopback(0) } });
    defer plaintext_only.stop(io);
    _ = try plaintext_only.acquire(io, .{ .handle = 1, .hashes = &.{hash} });
    var state: mse.duplex.Duplex = undefined;
    try std.testing.expect(std.meta.isError(open_encrypted(
        io,
        plain_status.address.?,
        hash,
        &state,
    )));
    try wait_rejected(&plaintext_only, io, 1);
    var forced: Listener = undefined;
    in_place.assign_defaults(Listener, &forced);
    const forced_status = try forced.start(io, .{
        .address = .{ .ip4 = .loopback(0) },
        .encryption = .{ .in_policy = .forced },
    });
    defer forced.stop(io);
    const route = try forced.acquire(io, .{ .handle = 1, .hashes = &.{hash} });
    const plain = try test_connect(io, forced_status.address.?);
    defer plain.close(io);
    try test_channel(io, plain).write_all(bytes[0..mse.socket.detect_bytes_len]);
    var received: [1]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 0), try test_channel(io, plain).read_some(
        &received,
        .none,
    ));
    try wait_rejected(&forced, io, 1);
    try std.testing.expect((try route.queue.take(io, route.ticket)) == null);
}

test "incoming listener: MSE garbage and mismatched handshake identity are rejected" {
    const io = testing_io;
    var listener: Listener = undefined;
    in_place.assign_defaults(Listener, &listener);
    const status = try listener.start(io, .{
        .address = .{ .ip4 = .loopback(0) },
        .handshake_timeout_ms = 10000,
        .encryption = encrypted_settings,
    });
    defer listener.stop(io);
    const route = try listener.acquire(io, .{ .handle = 1, .hashes = &.{ @splat(1), @splat(2) } });
    const garbage = try test_connect(io, status.address.?);
    defer garbage.close(io);
    const noise: [96 + mse.handshake.padding_bytes_max + 21]u8 = @splat(0x5a);
    try test_channel(io, garbage).write_all(&noise);
    try wait_rejected(&listener, io, 1);
    var state: mse.duplex.Duplex = undefined;
    var client = try open_encrypted(io, status.address.?, @splat(1), &state);
    defer client.close(io);
    var bytes: [handshake.handshake_bytes_len]u8 = undefined;
    try encrypted_channel(io, client.stream, client.channel_encryption()).write_all(
        try handshake.encode_handshake(.{ .info_hash = @splat(2), .peer_id = @splat(3) }, &bytes),
    );
    try wait_rejected(&listener, io, 2);
    try std.testing.expect((try route.queue.take(io, route.ticket)) == null);
}

test "incoming listener: truncated MSE handshake expires as a rejection" {
    const io = testing_io;
    var listener: Listener = undefined;
    in_place.assign_defaults(Listener, &listener);
    const status = try listener.start(io, .{
        .address = .{ .ip4 = .loopback(0) },
        .handshake_timeout_ms = 50,
        .encryption = encrypted_settings,
    });
    defer listener.stop(io);
    _ = try listener.acquire(io, .{ .handle = 1, .hashes = &.{@splat(1)} });
    const partial = try test_connect(io, status.address.?);
    defer partial.close(io);
    const noise: [60]u8 = @splat(0x5a);
    try test_channel(io, partial).write_all(&noise);
    try wait_rejected(&listener, io, 1);
    const closed = try test_connect(io, status.address.?);
    try test_channel(io, closed).write_all(&noise);
    closed.close(io);
    try wait_rejected(&listener, io, 2);
}

const HalfOpen = struct {
    streams: [readers_max - 1]Io.net.Stream = undefined,
    count: usize = 0,

    fn open(self: *HalfOpen, listener: *Listener, io: Io, address: Io.net.IpAddress) !void {
        const accepted = listener.snapshot(io).accepted;
        const noise: [mse.socket.detect_bytes_len + 1]u8 = @splat(0x5a);
        for (&self.streams) |*stream| {
            stream.* = try test_connect(io, address);
            self.count += 1;
            try test_channel(io, stream.*).write_all(&noise);
        }
        try wait_accepted(listener, io, accepted + self.count);
    }

    fn close(self: *HalfOpen, io: Io) void {
        for (self.streams[0..self.count]) |stream| stream.close(io);
    }
};

fn wait_encryption_slots(listener: *Listener, io: Io, count: usize) !void {
    for (0..10000) |_| {
        var used: usize = 0;
        for (listener.encryption_slots()) |*slot| {
            if (slot.used.load(.acquire)) used += 1;
        }
        if (used == count) return;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    return error.Timeout;
}

const EncryptedPeer = struct {
    state: mse.duplex.Duplex = undefined,
    connection: ?peer.Connection = null,
    accepted: ?incoming.Accepted = null,

    fn admit(self: *EncryptedPeer, io: Io, address: Io.net.IpAddress, route: Route) !void {
        const hash: [20]u8 = @splat(1);
        self.connection = try open_encrypted(io, address, hash, &self.state);
        const connection = &self.connection.?;
        var bytes: [handshake.handshake_bytes_len]u8 = undefined;
        const channel = encrypted_channel(io, connection.stream, connection.channel_encryption());
        try channel.write_all(try handshake.encode_handshake(.{
            .info_hash = hash,
            .peer_id = @splat(4),
        }, &bytes));
        self.accepted = try wait_route(route, io);
    }

    fn close(self: *EncryptedPeer, io: Io) void {
        if (self.connection) |*connection| connection.close(io);
        if (self.accepted) |accepted| accepted.close(io);
    }
};

test "incoming listener: half-open encrypted connections cannot take the slots of real peers" {
    const io = testing_io;
    const connections_limit = 3;
    var entries: [2]routes.Entry = @splat(.{});
    var queues: [2]incoming.Queue = @splat(.{});
    var slots: [connections_limit + readers_max + 1]mse.duplex.Slot = @splat(.{});
    var listener: Listener = undefined;
    in_place.assign_defaults(Listener, &listener);
    var pending: [queues.len * incoming.burst_max]incoming.Accepted = undefined;
    listener.attach(.{
        .entries = &entries,
        .queues = &queues,
        .pending = &pending,
        .encryption_slots = &slots,
    });
    listener.limit_encrypted(connections_limit);
    try std.testing.expectEqual(
        @as(usize, connections_limit + readers_max),
        listener.encryption_slots().len,
    );
    const status = try listener.start(io, .{
        .address = .{ .ip4 = .loopback(0) },
        .handshake_timeout_ms = 60000,
        .encryption = encrypted_settings,
    });
    defer listener.stop(io);
    const route = try listener.acquire(io, .{ .handle = 1, .hashes = &.{@splat(1)} });
    var half_open: HalfOpen = .{};
    defer half_open.close(io);
    try half_open.open(&listener, io, status.address.?);
    try wait_encryption_slots(&listener, io, readers_max - 1);
    var peers: [connections_limit]EncryptedPeer = @splat(.{});
    defer for (&peers) |*entry| entry.close(io);
    for (&peers) |*entry| try entry.admit(io, status.address.?, route);
    try wait_encryption_slots(&listener, io, readers_max - 1 + connections_limit);
    try std.testing.expectEqual(@as(u64, 0), listener.snapshot(io).rejected);
}

test "incoming listener: more connections than readers finish without evicting a young one" {
    const io = testing_io;
    const burst = readers_max + 8;
    var listener: Listener = undefined;
    in_place.assign_defaults(Listener, &listener);
    listener.handshake_grace_ms = 60000;
    const status = try listener.start(io, .{
        .address = .{ .ip4 = .loopback(0) },
        .handshake_timeout_ms = 60000,
    });
    defer listener.stop(io);
    const hash: [20]u8 = @splat(1);
    const route = try listener.acquire(io, .{ .handle = 1, .hashes = &.{hash} });
    var streams: [burst]Io.net.Stream = undefined;
    var opened: usize = 0;
    defer for (streams[0..opened]) |stream| stream.close(io);
    for (&streams) |*stream| {
        stream.* = try test_connect(io, status.address.?);
        opened += 1;
    }
    try wait_accepted(&listener, io, readers_max + 1);
    var bytes: [handshake.handshake_bytes_len]u8 = undefined;
    _ = try handshake.encode_handshake(.{ .info_hash = hash, .peer_id = @splat(3) }, &bytes);
    for (streams) |stream| {
        try test_channel(io, stream).write_all(&bytes);
        const accepted = try wait_route(route, io);
        accepted.close(io);
    }
    try std.testing.expectEqual(@as(u64, burst), listener.snapshot(io).dispatched);
    try std.testing.expectEqual(@as(u64, 0), listener.snapshot(io).rejected);
}

const OriginFixture = struct {
    table: *relay_origins.Table,
    controller: *ip_filter_controller.Controller,
    listener: *Listener,
    status: Snapshot,

    fn init(io: Io) !OriginFixture {
        const allocator = std.testing.allocator;
        const table = try allocator.create(relay_origins.Table);
        errdefer allocator.destroy(table);
        in_place.assign_defaults(relay_origins.Table, table);
        const controller = try allocator.create(ip_filter_controller.Controller);
        errdefer allocator.destroy(controller);
        in_place.assign_defaults(ip_filter_controller.Controller, controller);
        const listener = try allocator.create(Listener);
        errdefer allocator.destroy(listener);
        in_place.assign_defaults(Listener, listener);
        const status = try listener.start(io, .{
            .address = .{ .ip4 = .loopback(0) },
            .peer_filter = controller,
            .origins = table,
        });
        return .{
            .table = table,
            .controller = controller,
            .listener = listener,
            .status = status,
        };
    }

    fn deinit(self: *OriginFixture, io: Io) void {
        self.listener.stop(io);
        std.testing.allocator.destroy(self.listener);
        std.testing.allocator.destroy(self.controller);
        std.testing.allocator.destroy(self.table);
    }

    fn relay(self: *OriginFixture, io: Io, real: Io.net.IpAddress) !Relayed {
        const stream = try test_connect(io, self.status.address.?);
        errdefer stream.close(io);
        const publisher: relay_origins.Publisher = .{ .table = self.table };
        const ticket = (try publisher.publish(io, stream, self.status.address.?, .{
            .address = real,
            .transport = .ssl,
        })).?;
        var bytes: [handshake.handshake_bytes_len]u8 = undefined;
        _ = try handshake.encode_handshake(.{
            .info_hash = @splat(1),
            .peer_id = @splat(2),
        }, &bytes);
        try test_channel(io, stream).write_all(&bytes);
        return .{ .stream = stream, .ticket = ticket };
    }
};

const Relayed = struct { stream: Io.net.Stream, ticket: relay_origins.Ticket };

test "incoming listener: relayed loopback connection exposes the real remote origin" {
    const io = testing_io;
    var fixture = try OriginFixture.init(io);
    defer fixture.deinit(io);
    const route = try fixture.listener.acquire(io, .{ .handle = 1, .hashes = &.{@splat(1)} });
    const real: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 203, 0, 113, 7 }, .port = 51413 } };
    const relayed = try fixture.relay(io, real);
    defer relayed.stream.close(io);
    defer fixture.table.retract(io, relayed.ticket);
    const accepted = try wait_route(route, io);
    defer accepted.close(io);
    try std.testing.expect(accepted.stream.socket.address.eql(&real));
    const origin = accepted.remote_override.?;
    try std.testing.expectEqual(relay_origins.Transport.ssl, origin.transport);
    try std.testing.expect(origin.address.?.eql(&real));
    try accepted.filter_lease.?.check();
    _ = try fixture.controller.ban_peer(io, real);
    try std.testing.expectError(error.IpAddressBlocked, accepted.filter_lease.?.check());
    const plain = try test_connect(io, fixture.status.address.?);
    defer plain.close(io);
    var bytes: [handshake.handshake_bytes_len]u8 = undefined;
    _ = try handshake.encode_handshake(.{ .info_hash = @splat(1), .peer_id = @splat(3) }, &bytes);
    try test_channel(io, plain).write_all(&bytes);
    const direct = try wait_route(route, io);
    defer direct.close(io);
    try std.testing.expect(direct.remote_override == null);
    try std.testing.expect(relay_origins.is_loopback(direct.stream.socket.address));
}

test "incoming listener: relayed connection from a blocked real address is refused" {
    const io = testing_io;
    var fixture = try OriginFixture.init(io);
    defer fixture.deinit(io);
    const route = try fixture.listener.acquire(io, .{ .handle = 1, .hashes = &.{@splat(1)} });
    const real: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 198, 51, 100, 4 }, .port = 6881 } };
    _ = try fixture.controller.ban_peer(io, real);
    const relayed = try fixture.relay(io, real);
    defer relayed.stream.close(io);
    defer fixture.table.retract(io, relayed.ticket);
    var received: [1]u8 = undefined;
    const closed = test_channel(io, relayed.stream).read_some(&received, .none) catch |err| blk: {
        if (err != error.ConnectionResetByPeer) return err;
        break :blk 0;
    };
    try std.testing.expectEqual(@as(usize, 0), closed);
    try wait_rejected(fixture.listener, io, 1);
    try std.testing.expect((try route.queue.take(io, route.ticket)) == null);
    try std.testing.expectEqual(@as(u64, 1), fixture.table.snapshot(io).refused);
    try std.testing.expectEqual(@as(u32, 0), fixture.controller.snapshot(io).tcp_connections);
}
