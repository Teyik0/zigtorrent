const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const lazy_memory = @import("../io/lazy_memory.zig");
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const mux = @import("../net/utp/multiplexer.zig");
const utp = @import("../net/utp/stream.zig");
const tcp_deadline = @import("../net/tcp_deadline.zig");
const ip_filter = @import("../net/ip_filter_controller.zig");
const relay_origins = @import("relay_origins.zig");

pub const endpoints_capacity = mux.capacity_session;
pub const bridges_inline_max = 4;
pub const engine_bridges_min = 16;
pub const engine_bridges_max = 255;
pub const engine_endpoints_min = 128;
pub const engine_datagrams_per_endpoint = 32;

pub fn engine_bridges(peers_count: u32) u16 {
    return @intCast(std.math.clamp(peers_count, engine_bridges_min, engine_bridges_max));
}

pub fn engine_capacity(bridges_len: u16) mux.Capacity {
    const wanted = @as(u32, bridges_len) + engine_endpoints_min - engine_bridges_min;
    const endpoints: u16 = @intCast(@min(wanted, mux.endpoints_capacity_max));
    return .{
        .endpoints = endpoints,
        .pending = 32,
        .tombstones = 32,
        .datagrams = endpoints * engine_datagrams_per_endpoint,
    };
}

pub const Region = struct {
    storage: mux.HeapStorage,
    bridges: []Bridge,

    pub fn init(allocator: std.mem.Allocator, bridges_len: u16) !Region {
        if (bridges_len < engine_bridges_min or bridges_len > engine_bridges_max)
            return error.InvalidUtpMuxCapacity;
        var storage = try mux.HeapStorage.init(allocator, engine_capacity(bridges_len));
        errdefer storage.deinit(allocator);
        const bridges = try lazy_memory.alloc(allocator, Bridge, bridges_len);
        for (bridges) |*bridge| lazy_memory.assign_defaults(allocator, Bridge, bridge);
        return .{ .storage = storage, .bridges = bridges };
    }

    pub fn deinit(self: *Region, allocator: std.mem.Allocator) void {
        lazy_memory.free(allocator, self.bridges);
        self.storage.deinit(allocator);
        self.* = undefined;
    }
};
pub const buffer_bytes = 16 * 1024;
pub const poll_ms = 20;
pub const busy_poll_ms = 1;
pub const first_read_timeout_ms = 2_000;
pub const idle_timeout_ms = 120_000;
pub const accept_poll_ms = 30_000;
pub const handshake_timeout_ms = 10_000;
pub const write_timeout_ms = 10_000;

pub const Config = struct {
    address: Io.net.IpAddress,
    target: Io.net.IpAddress,
    peer_filter: ?*ip_filter.Controller = null,
    origins: ?*relay_origins.Table = null,
    multiplexer_region: ?mux.Region = null,
    bridges: ?[]Bridge = null,
    tuning_source: ?*mux.TuningSource = null,
    datagram_sink: ?mux.DatagramSink = null,
    first_read_timeout_ms: u32 = first_read_timeout_ms,
};

pub const Snapshot = struct {
    address: ?Io.net.IpAddress = null,
    accepted: u64 = 0,
    relayed: u64 = 0,
    dropped: u64 = 0,
    bytes_inbound: u64 = 0,
    bytes_outbound: u64 = 0,
    endpoints_capacity: u16 = 0,
    bridges_capacity: u16 = 0,
    failure: ?anyerror = null,
};

pub const Bridge = struct {
    busy: std.atomic.Value(bool) = .init(false),
    workspace: utp.Workspace = undefined,
    inbound: [buffer_bytes]u8 = undefined,
    outbound: [buffer_bytes]u8 = undefined,
};

pub const Service = struct {
    multiplexer: mux.Multiplexer = .{},
    mutex: Io.Mutex = .init,
    group: Io.Group = .init,
    running: bool = false,
    stopping: std.atomic.Value(bool) = .init(false),
    address: ?Io.net.IpAddress = null,
    target: Io.net.IpAddress = .{ .ip4 = .loopback(0) },
    first_read_timeout_ms: u32 = first_read_timeout_ms,
    publisher: relay_origins.Publisher = .{},
    counters: Snapshot = .{},
    endpoints: mux.Storage(endpoints_capacity) = undefined,
    bridges_inline: [bridges_inline_max]Bridge = @splat(.{}),
    bridges: []Bridge = &.{},
    bridges_used: usize = 0,

    pub fn start(self: *Service, io: Io, config: Config) !Snapshot {
        if (self.running) return error.AlreadyRunning;
        const bridges = config.bridges orelse &self.bridges_inline;
        if (bridges.len == 0 or bridges.len > mux.endpoints_capacity_max)
            return error.InvalidBridgeCapacity;
        const region = config.multiplexer_region orelse self.endpoints.region();
        const capacity = try region.capacity();
        in_place.assign_defaults(@TypeOf(self.multiplexer), &self.multiplexer);
        const reused = bridges.ptr == self.bridges.ptr and bridges.len == self.bridges.len;
        if (reused) for (bridges[0..self.bridges_used]) |*bridge| {
            bridge.busy.store(false, .release);
        };
        self.bridges = bridges;
        self.bridges_used = 0;
        self.counters = .{
            .endpoints_capacity = capacity.endpoints,
            .bridges_capacity = @intCast(bridges.len),
        };
        self.stopping.store(false, .release);
        try self.multiplexer.start(io, .{
            .tuning_source = config.tuning_source,
            .address = config.address,
            .peer_filter = if (config.peer_filter) |filter| mux.controller_filter(filter) else null,
            .region = region,
            .datagram_sink = config.datagram_sink,
        });
        errdefer self.multiplexer.stop(io) catch {};
        self.target = config.target;
        self.first_read_timeout_ms = config.first_read_timeout_ms;
        self.publisher = .{ .table = config.origins, .peer_filter = config.peer_filter };
        self.address = try self.multiplexer.address(io);
        self.group = .init;
        try self.group.concurrent(io, accept_loop, .{ self, io });
        self.running = true;
        return self.snapshot(io);
    }

    pub fn stop(self: *Service, io: Io) void {
        if (!self.running) return;
        self.stopping.store(true, .release);
        self.multiplexer.request_stop(io);
        self.group.cancel(io);
        self.multiplexer.stop(io) catch |err| self.record_failure(io, err);
        self.running = false;
        self.address = null;
    }

    pub fn snapshot(self: *Service, io: Io) Snapshot {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        var result = self.counters;
        result.address = self.address;
        return result;
    }

    pub fn shared_multiplexer(self: *Service) ?*mux.Multiplexer {
        return if (self.running) &self.multiplexer else null;
    }

    fn record_failure(self: *Service, io: Io, err: anyerror) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.counters.failure = err;
    }

    fn count(self: *Service, io: Io, field: Counted) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        switch (field) {
            .accepted => self.counters.accepted +|= 1,
            .relayed => self.counters.relayed +|= 1,
            .dropped => self.counters.dropped +|= 1,
        }
    }

    fn add_bytes(self: *Service, io: Io, inbound_bytes: usize, outbound_bytes: usize) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.counters.bytes_inbound +|= inbound_bytes;
        self.counters.bytes_outbound +|= outbound_bytes;
    }

    fn accept_loop(self: *Service, io: Io) void {
        while (!self.stopping.load(.acquire)) {
            const finish_us = now_us(io) + accept_poll_ms * 1000;
            const handle = self.multiplexer.accept(io, finish_us) catch |err| switch (err) {
                error.Timeout => continue,
                error.Canceled => return,
                else => {
                    if (self.stopping.load(.acquire)) return;
                    self.record_failure(io, err);
                    return;
                },
            };
            self.count(io, .accepted);
            self.dispatch(io, handle);
        }
    }

    fn dispatch(self: *Service, io: Io, handle: mux.Handle) void {
        for (self.bridges, 0..) |*bridge, index| {
            if (bridge.busy.cmpxchgStrong(false, true, .acq_rel, .acquire) != null) continue;
            self.bridges_used = @max(self.bridges_used, index + 1);
            self.group.concurrent(io, run_bridge, .{ self, io, bridge, handle }) catch {
                bridge.busy.store(false, .release);
                break;
            };
            return;
        }
        handle.owner.release(handle, io);
        self.count(io, .dropped);
    }

    fn run_bridge(self: *Service, io: Io, bridge: *Bridge, handle: mux.Handle) void {
        defer bridge.busy.store(false, .release);
        const outcome = self.relay(io, bridge, handle) catch |err| {
            if (err != error.Canceled) self.record_failure(io, err);
            self.count(io, .dropped);
            return;
        };
        self.count(io, outcome);
    }

    fn relay(self: *Service, io: Io, bridge: *Bridge, handle: mux.Handle) !Counted {
        var stream = try utp.Stream.from_multiplexer(io, handle, .{
            .timeout_ms = handshake_timeout_ms,
            .close_on_eof = true,
        }, &bridge.workspace);
        defer stream.deinit();
        try self.publisher.admit(io, stream.address);
        const first_wait_ms = self.first_read_timeout_ms;
        const first_len = try read_stream(&stream, &bridge.inbound, first_wait_ms) orelse {
            stream.abandon();
            return .dropped;
        };
        if (first_len == 0) return .dropped;
        const local = try tcp_deadline.connect(io, self.target, timeout_ms(handshake_timeout_ms));
        defer local.close(io);
        const ticket = try self.publisher.publish(io, local, self.target, .{
            .address = stream.address,
            .transport = .utp,
        });
        defer relay_origins.retract(io, ticket);
        try write_local(io, local, bridge.inbound[0..first_len]);
        self.add_bytes(io, first_len, 0);
        try self.pump(io, bridge, &stream, local);
        stream.finish_or_abort(now_us(io) + write_timeout_ms * 1000) catch {};
        return .relayed;
    }

    fn pump(
        self: *Service,
        io: Io,
        bridge: *Bridge,
        stream: *utp.Stream,
        local: Io.net.Stream,
    ) !void {
        var last_activity_ms = now_ms(io);
        var outbound_moved = false;
        while (now_ms(io) - last_activity_ms < idle_timeout_ms) {
            if (self.stopping.load(.acquire)) return error.Canceled;
            const inbound = try read_stream(stream, &bridge.inbound, wait_ms(outbound_moved));
            if (inbound) |length| {
                if (length == 0) return;
                try write_local(io, local, bridge.inbound[0..length]);
                last_activity_ms = now_ms(io);
            }
            const outbound = try read_local(io, local, &bridge.outbound, wait_ms(inbound != null));
            if (outbound) |length| {
                if (length == 0) return;
                try stream.write_all_until(
                    bridge.outbound[0..length],
                    now_us(io) + write_timeout_ms * 1000,
                );
                last_activity_ms = now_ms(io);
            }
            outbound_moved = outbound != null;
            self.add_bytes(io, inbound orelse 0, outbound orelse 0);
        }
        return error.Timeout;
    }
};

const Counted = enum { accepted, relayed, dropped };

fn wait_ms(other_side_moved: bool) u32 {
    return if (other_side_moved) busy_poll_ms else poll_ms;
}

fn read_stream(stream: *utp.Stream, output: []u8, wait: u32) !?usize {
    const finish_us = now_us(stream.io) + @as(u64, wait) * 1000;
    return stream.read_some(output, finish_us) catch |err| switch (err) {
        error.Timeout => null,
        else => err,
    };
}

fn read_local(io: Io, local: Io.net.Stream, output: []u8, wait: u32) !?usize {
    var slices = [_][]u8{output};
    const result = io.operateTimeout(.{ .net_read = .{
        .socket_handle = local.socket.handle,
        .data = &slices,
    } }, timeout_ms(wait)) catch |err| switch (err) {
        error.Timeout => return null,
        else => return err,
    };
    return (try result.net_read).data_len;
}

fn write_local(io: Io, local: Io.net.Stream, bytes: []const u8) !void {
    var offset: usize = 0;
    while (offset < bytes.len) {
        const result = try io.operateTimeout(.{ .net_write = .{
            .socket_handle = local.socket.handle,
            .data = &.{bytes[offset..]},
            .header = &.{},
        } }, timeout_ms(write_timeout_ms));
        const written = try result.net_write;
        if (written == 0) return error.EndOfStream;
        offset += written;
    }
}

fn timeout_ms(milliseconds: u32) Io.Timeout {
    return .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(milliseconds) } };
}

fn now_ms(io: Io) i64 {
    return @intCast(Io.Clock.awake.now(io).toMilliseconds());
}

fn now_us(io: Io) u64 {
    return @intCast(@divTrunc(Io.Clock.awake.now(io).nanoseconds, 1000));
}

test "uTP ingress: crossed inbound uTP stream is relayed byte-exact to the TCP target" {
    const io = testing_io;
    var target = try @import("../net/tcp_listener.zig").listen(io, .{
        .address = .{ .ip4 = .loopback(0) },
        .kernel_backlog = 1,
    });
    defer target.deinit(io);
    const service = try std.testing.allocator.create(Service);
    defer std.testing.allocator.destroy(service);
    in_place.assign_defaults(Service, service);
    const started = try service.start(io, .{
        .address = .{ .ip4 = .loopback(0) },
        .target = target.socket.address,
    });
    defer service.stop(io);
    try std.testing.expect(service.shared_multiplexer() != null);
    try std.testing.expectError(error.AlreadyRunning, service.start(io, .{
        .address = .{ .ip4 = .loopback(0) },
        .target = target.socket.address,
    }));
    const workspace = try std.testing.allocator.create(utp.Workspace);
    defer std.testing.allocator.destroy(workspace);
    var client = try utp.Stream.connect(io, .{
        .address = started.address.?,
        .timeout_ms = 3000,
    }, workspace);
    defer client.deinit();
    try client.write_all_until("ping", now_us(io) + 3_000_000);
    const accepted = try tcp_deadline.accept(io, &target, timeout_ms(3000));
    defer accepted.close(io);
    var received: [4]u8 = undefined;
    var length: usize = 0;
    while (length < received.len) {
        const pending = received[length..];
        const count_bytes = (try read_local(io, accepted, pending, poll_ms)) orelse continue;
        if (count_bytes == 0) return error.EndOfStream;
        length += count_bytes;
    }
    try std.testing.expectEqualStrings("ping", &received);
    try write_local(io, accepted, "pong");
    var reply: [4]u8 = undefined;
    try client.read_all_until(&reply, now_us(io) + 3_000_000);
    try std.testing.expectEqualStrings("pong", &reply);
    try std.testing.expectEqual(@as(u64, 1), service.snapshot(io).accepted);
}

test "uTP ingress: a silent uTP peer is abandoned before it reaches the TCP target" {
    const io = testing_io;
    var target = try @import("../net/tcp_listener.zig").listen(io, .{
        .address = .{ .ip4 = .loopback(0) },
        .kernel_backlog = 1,
    });
    defer target.deinit(io);
    const service = try std.testing.allocator.create(Service);
    defer std.testing.allocator.destroy(service);
    in_place.assign_defaults(Service, service);
    const started = try service.start(io, .{
        .address = .{ .ip4 = .loopback(0) },
        .target = target.socket.address,
        .first_read_timeout_ms = 50,
    });
    defer service.stop(io);
    const workspace = try std.testing.allocator.create(utp.Workspace);
    defer std.testing.allocator.destroy(workspace);
    var client = try utp.Stream.connect(io, .{
        .address = started.address.?,
        .timeout_ms = 3000,
    }, workspace);
    defer client.deinit();
    var dropped = false;
    for (0..3000) |_| {
        if (service.snapshot(io).dropped == 1) {
            dropped = true;
            break;
        }
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    try std.testing.expect(dropped);
    try std.testing.expectError(error.Timeout, tcp_deadline.accept(io, &target, timeout_ms(50)));
    try std.testing.expect(service.snapshot(io).failure == null);
}

test "uTP ingress: IP filter drops a blocked SYN before any relay starts" {
    const io = testing_io;
    const filter = try std.testing.allocator.create(ip_filter.Controller);
    defer std.testing.allocator.destroy(filter);
    in_place.assign_defaults(ip_filter.Controller, filter);
    _ = try filter.ban_peer(io, .{ .ip4 = .loopback(0) });
    const service = try std.testing.allocator.create(Service);
    defer std.testing.allocator.destroy(service);
    in_place.assign_defaults(Service, service);
    const started = try service.start(io, .{
        .address = .{ .ip4 = .loopback(0) },
        .target = .{ .ip4 = .loopback(9) },
        .peer_filter = filter,
    });
    defer service.stop(io);
    const workspace = try std.testing.allocator.create(utp.Workspace);
    defer std.testing.allocator.destroy(workspace);
    const target = started.address.?;
    if (utp.Stream.connect(io, .{ .address = target, .timeout_ms = 400 }, workspace)) |connected| {
        var stream = connected;
        stream.deinit();
        return error.TestUnexpectedResult;
    } else |_| {}
    try std.testing.expect(service.multiplexer.snapshot(io).filtered_peers >= 1);
    try std.testing.expectEqual(@as(u64, 0), service.snapshot(io).accepted);
}

test "uTP ingress: relayed connection reaches the TCP listener with the real uTP address" {
    const io = testing_io;
    const listener_module = @import("incoming_listener.zig");
    const allocator = std.testing.allocator;
    const origins = try allocator.create(relay_origins.Table);
    defer allocator.destroy(origins);
    in_place.assign_defaults(relay_origins.Table, origins);
    const listener = try allocator.create(listener_module.Listener);
    defer allocator.destroy(listener);
    in_place.assign_defaults(listener_module.Listener, listener);
    const status = try listener.start(io, .{
        .address = .{ .ip4 = .loopback(0) },
        .origins = origins,
    });
    defer listener.stop(io);
    const route = try listener.acquire(io, .{ .handle = 1, .hashes = &.{@splat(4)} });
    const service = try allocator.create(Service);
    defer allocator.destroy(service);
    in_place.assign_defaults(Service, service);
    const started = try service.start(io, .{
        .address = .{ .ip4 = .loopback(0) },
        .target = status.address.?,
        .origins = origins,
    });
    defer service.stop(io);
    const workspace = try allocator.create(utp.Workspace);
    defer allocator.destroy(workspace);
    var client = try utp.Stream.connect(io, .{
        .address = started.address.?,
        .timeout_ms = 3000,
    }, workspace);
    defer client.deinit();
    const handshake = @import("../peer/handshake.zig");
    var bytes: [handshake.handshake_bytes_len]u8 = undefined;
    _ = try handshake.encode_handshake(.{ .info_hash = @splat(4), .peer_id = @splat(5) }, &bytes);
    try client.write_all_until(&bytes, now_us(io) + 3_000_000);
    const accepted = for (0..3000) |_| {
        if (try route.queue.take(io, route.ticket)) |value| break value;
        try io.sleep(.fromMilliseconds(1), .awake);
    } else return error.Timeout;
    defer accepted.close(io);
    const origin = accepted.remote_override.?;
    try std.testing.expectEqual(relay_origins.Transport.utp, origin.transport);
    try std.testing.expectEqual(client.socket.address.getPort(), origin.address.?.getPort());
    try std.testing.expectEqual(
        client.socket.address.getPort(),
        accepted.stream.socket.address.getPort(),
    );
    try std.testing.expectEqual(@as(u32, 1), origins.snapshot(io).active);
}

test "uTP ingress: endpoint and bridge capacities come from startup regions" {
    const io = testing_io;
    const allocator = std.testing.allocator;
    const service = try allocator.create(Service);
    defer allocator.destroy(service);
    in_place.assign_defaults(Service, service);
    const target: Io.net.IpAddress = .{ .ip4 = .loopback(9) };
    const started = try service.start(io, .{
        .address = .{ .ip4 = .loopback(0) },
        .target = target,
    });
    try std.testing.expectEqual(endpoints_capacity.endpoints, started.endpoints_capacity);
    try std.testing.expectEqual(@as(u16, bridges_inline_max), started.bridges_capacity);
    try std.testing.expectEqual(
        endpoints_capacity.endpoints,
        service.multiplexer.snapshot(io).endpoints_capacity,
    );
    service.stop(io);
    const capacity: mux.Capacity = .{
        .endpoints = 128,
        .pending = 32,
        .tombstones = 32,
        .datagrams = 128 * 32,
    };
    var storage = try mux.HeapStorage.init(allocator, capacity);
    defer storage.deinit(allocator);
    const bridges = try allocator.alloc(Bridge, 1);
    defer allocator.free(bridges);
    try std.testing.expectError(error.InvalidBridgeCapacity, service.start(io, .{
        .address = .{ .ip4 = .loopback(0) },
        .target = target,
        .bridges = bridges[0..0],
    }));
    const expanded = try service.start(io, .{
        .address = .{ .ip4 = .loopback(0) },
        .target = target,
        .multiplexer_region = storage.region,
        .bridges = bridges,
    });
    defer service.stop(io);
    try std.testing.expectEqual(@as(u16, 128), expanded.endpoints_capacity);
    try std.testing.expectEqual(@as(u16, 1), expanded.bridges_capacity);
    try std.testing.expectEqual(@as(u16, 128), service.multiplexer.snapshot(io).endpoints_capacity);
}
