const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const filter = @import("ip_filter.zig");
const rules = @import("ip_filter_rules.zig");
const stream_abort = @import("stream_abort.zig");

pub const tcp_connections_max = 512;
pub const TcpRegistration = struct {
    stream: Io.net.Stream,
    peer_address: Io.net.IpAddress,
};
pub const TcpLease = struct {
    owner: *Controller,
    io: Io,
    index: u16,
    generation: u64,

    pub fn check(self: TcpLease) !void {
        try self.owner.check_tcp(self);
    }

    pub fn release(self: TcpLease) void {
        self.owner.release_tcp(self);
    }
};
const TcpConnection = struct {
    stream: ?Io.net.Stream = null,
    peer_address: Io.net.IpAddress = undefined,
    generation: std.atomic.Value(u64) = .init(0),
    blocked: std.atomic.Value(bool) = .init(false),
    shutdown_complete: bool = false,

    fn occupy(self: *TcpConnection, options: TcpRegistration, generation: u64) void {
        self.stream = options.stream;
        self.peer_address = options.peer_address;
        self.shutdown_complete = false;
        self.blocked.store(false, .release);
        self.generation.store(generation, .release);
    }

    fn vacate(self: *TcpConnection) void {
        self.generation.store(0, .release);
        self.blocked.store(false, .release);
        self.stream = null;
        self.shutdown_complete = false;
    }
};

pub const Snapshot = struct {
    revision: u64,
    ranges_count: u32,
    denied_checks: u64,
    port_rules_count: u32,
    denied_ports: u64,
    tcp_connections: u32,
    pending_tcp_shutdowns: u32,
    tcp_shutdown_attempts: u64,
    tcp_shutdown_failures: u64,
    last_tcp_shutdown_failure: ?anyerror,
};

pub const Controller = struct {
    configuration_mutex: Io.Mutex = .init,
    mutex: Io.Mutex = .init,
    active: [filter.ranges_max]filter.Range = undefined,
    staging: [filter.ranges_max]filter.Range = undefined,
    active_length: u32 = 0,
    revision: u64 = 0,
    denied_checks: u64 = 0,
    ports: rules.PortFilter = .{},
    denied_ports: u64 = 0,
    tcp_connections: [tcp_connections_max]TcpConnection = undefined,
    tcp_connections_used: std.atomic.Value(u16) = .init(0),
    tcp_generation: u64 = 0,
    tcp_shutdown_attempts: u64 = 0,
    tcp_shutdown_failures: u64 = 0,
    last_tcp_shutdown_failure: ?anyerror = null,

    pub fn configure(self: *Controller, io: Io, ranges: []const filter.Range) !Snapshot {
        try self.configuration_mutex.lock(io);
        defer self.configuration_mutex.unlock(io);
        const table = try filter.compile(ranges, &self.staging);
        return self.publish(io, table);
    }

    pub fn ban(self: *Controller, io: Io, address: Io.net.IpAddress) !Snapshot {
        try self.configuration_mutex.lock(io);
        defer self.configuration_mutex.unlock(io);
        try self.mutex.lock(io);
        const current: filter.Table = .{ .ranges = self.active[0..self.active_length] };
        if (current.contains(address)) {
            self.shutdown_denied_tcp_locked(io);
            const result = self.snapshot_locked();
            self.mutex.unlock(io);
            return result;
        }
        if (self.active_length == filter.ranges_max) {
            self.mutex.unlock(io);
            return error.TooManyIpFilterRanges;
        }
        const length = self.active_length;
        @memcpy(self.staging[0..length], self.active[0..length]);
        self.mutex.unlock(io);
        self.staging[length] = try filter.Range.addresses(address, address);
        const table = try filter.compile(self.staging[0 .. length + 1], &self.staging);
        return self.publish(io, table);
    }

    pub fn allows(self: *Controller, io: Io, address: Io.net.IpAddress) bool {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const table: filter.Table = .{ .ranges = self.active[0..self.active_length] };
        if (!table.contains(address)) return true;
        self.denied_checks +|= 1;
        return false;
    }

    pub fn require(self: *Controller, io: Io, address: Io.net.IpAddress) !void {
        if (!self.allows(io, address)) return error.IpAddressBlocked;
    }

    pub fn require_peer(self: *Controller, io: Io, address: Io.net.IpAddress) !void {
        try self.require(io, filter.peer_address(address));
        try self.require_port(io, address.getPort());
    }

    pub fn require_port(self: *Controller, io: Io, port: u16) !void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.ports.allows(port)) return;
        self.denied_ports +|= 1;
        return error.PortBlocked;
    }

    pub fn configure_ports(self: *Controller, io: Io, input: []const rules.PortRule) !Snapshot {
        const compiled = try rules.PortFilter.compile(input);
        try self.configuration_mutex.lock(io);
        defer self.configuration_mutex.unlock(io);
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        if (self.revision == std.math.maxInt(u64)) return error.GenerationExhausted;
        self.ports = compiled;
        self.revision += 1;
        return self.snapshot_locked();
    }

    pub fn configure_rules(
        self: *Controller,
        io: Io,
        input: []const rules.Rule,
        workspace: *rules.Workspace,
    ) !Snapshot {
        try self.configuration_mutex.lock(io);
        defer self.configuration_mutex.unlock(io);
        const blocked = try rules.compile(input, workspace);
        const table = try filter.compile(blocked, &self.staging);
        return self.publish(io, table);
    }

    pub fn enforcing(self: *Controller, io: Io) bool {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return self.active_length != 0 or self.ports.rules_count != 0;
    }

    pub fn ban_peer(self: *Controller, io: Io, address: Io.net.IpAddress) !Snapshot {
        return self.ban(io, filter.peer_address(address));
    }

    pub fn snapshot(self: *Controller, io: Io) Snapshot {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return self.snapshot_locked();
    }

    pub fn register_tcp(self: *Controller, io: Io, options: TcpRegistration) !TcpLease {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        const table: filter.Table = .{ .ranges = self.active[0..self.active_length] };
        const address = filter.peer_address(options.peer_address);
        if (table.contains(address)) {
            self.denied_checks +|= 1;
            return error.IpAddressBlocked;
        }
        if (self.tcp_generation == std.math.maxInt(u64)) return error.GenerationExhausted;
        var vacant: ?usize = null;
        for (self.used_tcp(), 0..) |connection, index| {
            if (connection.stream) |stream| {
                if (stream.socket.handle == options.stream.socket.handle)
                    return error.DuplicateIpFilterConnection;
            } else if (vacant == null) vacant = index;
        }
        const index = vacant orelse try self.grow_tcp();
        self.tcp_generation += 1;
        self.tcp_connections[index].occupy(.{
            .stream = options.stream,
            .peer_address = address,
        }, self.tcp_generation);
        return .{
            .owner = self,
            .io = io,
            .index = @intCast(index),
            .generation = self.tcp_generation,
        };
    }

    fn used_tcp(self: *const Controller) []const TcpConnection {
        return self.tcp_connections[0..self.tcp_connections_used.load(.monotonic)];
    }

    fn grow_tcp(self: *Controller) !usize {
        const used = self.tcp_connections_used.load(.monotonic);
        if (used == tcp_connections_max) return error.ConnectionCapacityExceeded;
        self.tcp_connections[used] = .{};
        self.tcp_connections_used.store(used + 1, .release);
        return used;
    }

    fn check_tcp(self: *Controller, lease: TcpLease) !void {
        if (lease.owner != self or lease.index >= self.tcp_connections_used.load(.acquire))
            return error.InvalidIpFilterLease;
        const connection = &self.tcp_connections[lease.index];
        if (connection.generation.load(.acquire) != lease.generation)
            return error.InvalidIpFilterLease;
        if (!connection.blocked.load(.acquire)) return;
        self.mutex.lockUncancelable(lease.io);
        defer self.mutex.unlock(lease.io);
        if (!self.current_tcp(lease)) return error.InvalidIpFilterLease;
        self.denied_checks +|= 1;
        return error.IpAddressBlocked;
    }

    fn release_tcp(self: *Controller, lease: TcpLease) void {
        self.mutex.lockUncancelable(lease.io);
        defer self.mutex.unlock(lease.io);
        if (self.current_tcp(lease)) self.tcp_connections[lease.index].vacate();
    }

    fn current_tcp(self: *const Controller, lease: TcpLease) bool {
        if (lease.owner != self or lease.index >= self.used_tcp().len) return false;
        const connection = &self.tcp_connections[lease.index];
        return connection.stream != null and
            connection.generation.load(.monotonic) == lease.generation;
    }

    fn publish(self: *Controller, io: Io, table: filter.Table) !Snapshot {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        if (self.revision == std.math.maxInt(u64)) return error.GenerationExhausted;
        @memcpy(self.active[0..table.ranges.len], table.ranges);
        self.active_length = @intCast(table.ranges.len);
        self.revision += 1;
        self.shutdown_denied_tcp_locked(io);
        return self.snapshot_locked();
    }

    fn shutdown_denied_tcp_locked(self: *Controller, io: Io) void {
        const previous = io.swapCancelProtection(.blocked);
        defer _ = io.swapCancelProtection(previous);
        const table: filter.Table = .{ .ranges = self.active[0..self.active_length] };
        const used = self.tcp_connections_used.load(.monotonic);
        for (self.tcp_connections[0..used]) |*connection| {
            const stream = connection.stream orelse continue;
            if (table.contains(connection.peer_address)) connection.blocked.store(true, .release);
            if (!connection.blocked.load(.monotonic) or connection.shutdown_complete) continue;
            self.tcp_shutdown_attempts +|= 1;
            stream_abort.abort(io, stream) catch |err| {
                self.tcp_shutdown_failures +|= 1;
                self.last_tcp_shutdown_failure = err;
                continue;
            };
            connection.shutdown_complete = true;
        }
    }

    fn snapshot_locked(self: *const Controller) Snapshot {
        var connections: u32 = 0;
        var pending: u32 = 0;
        for (self.used_tcp()) |connection| {
            if (connection.stream == null) continue;
            connections += 1;
            if (connection.blocked.load(.monotonic) and !connection.shutdown_complete) pending += 1;
        }
        return .{
            .revision = self.revision,
            .ranges_count = self.active_length,
            .denied_checks = self.denied_checks,
            .port_rules_count = self.ports.rules_count,
            .denied_ports = self.denied_ports,
            .tcp_connections = connections,
            .pending_tcp_shutdowns = pending,
            .tcp_shutdown_attempts = self.tcp_shutdown_attempts,
            .tcp_shutdown_failures = self.tcp_shutdown_failures,
            .last_tcp_shutdown_failure = self.last_tcp_shutdown_failure,
        };
    }
};

test "IP filter controller: replacement failure preserves the active policy and revision" {
    const io = testing_io;
    const controller = try std.testing.allocator.create(Controller);
    defer std.testing.allocator.destroy(controller);
    in_place.assign_defaults(@TypeOf(controller.*), controller);
    const blocked: Io.net.IpAddress = .{ .ip4 = .loopback(1234) };
    const allowed = try Io.net.IpAddress.parse("192.0.2.7", 0);
    const range = try filter.Range.addresses(blocked, blocked);
    _ = try controller.configure(io, &.{range});
    const saved = controller.snapshot(io);
    try std.testing.expectError(error.InvalidIpFilterRange, controller.configure(io, &.{
        .{ .first = 3, .last = 1 },
    }));
    try std.testing.expectEqualDeep(saved, controller.snapshot(io));
    try std.testing.expect(!controller.allows(io, blocked));
    try std.testing.expect(controller.allows(io, allowed));
    controller.revision = std.math.maxInt(u64);
    const exhausted = controller.snapshot(io);
    try std.testing.expectError(error.GenerationExhausted, controller.configure(io, &.{}));
    try std.testing.expectEqualDeep(exhausted, controller.snapshot(io));
    try std.testing.expect(!controller.allows(io, blocked));
}

test "IP filter controller: family-specific bans and IPv6 spelling aliases remain idempotent" {
    const io = testing_io;
    const controller = try std.testing.allocator.create(Controller);
    defer std.testing.allocator.destroy(controller);
    in_place.assign_defaults(@TypeOf(controller.*), controller);
    const first = try Io.net.IpAddress.parse("192.0.2.7", 1);
    const second = try Io.net.IpAddress.parse("2001:db8::7", 2);
    const mapped = try Io.net.IpAddress.parse("::ffff:192.0.2.7", 3);
    try std.testing.expect(controller.allows(io, first));
    const banned = try controller.ban(io, first);
    try std.testing.expectEqual(@as(u64, 1), banned.revision);
    const mapped_ban = try controller.ban(io, mapped);
    try std.testing.expectEqual(@as(u64, 2), mapped_ban.revision);
    try std.testing.expectEqualDeep(mapped_ban, try controller.ban(
        io,
        try Io.net.IpAddress.parse("0:0:0:0:0:ffff:c000:207", 0),
    ));
    try std.testing.expectError(error.IpAddressBlocked, controller.require(io, mapped));
    const both = try controller.ban(io, second);
    try std.testing.expectEqual(@as(u32, 3), both.ranges_count);
    try std.testing.expectEqual(@as(u64, 3), both.revision);
    const cleared = try controller.configure(io, &.{});
    try std.testing.expectEqual(@as(u64, 4), cleared.revision);
    try std.testing.expectEqual(@as(u64, 1), cleared.denied_checks);
    try std.testing.expect(controller.allows(io, first));
    try std.testing.expect(controller.allows(io, second));
}

test "IP filter controller: saturated bans reject without losing an existing decision" {
    const io = testing_io;
    const controller = try std.testing.allocator.create(Controller);
    defer std.testing.allocator.destroy(controller);
    in_place.assign_defaults(@TypeOf(controller.*), controller);
    const ranges = try std.testing.allocator.alloc(filter.Range, filter.ranges_max);
    defer std.testing.allocator.free(ranges);
    for (ranges, 0..) |*range, index| range.* = .{ .first = index * 2, .last = index * 2 };
    _ = try controller.configure(io, ranges);
    const saved = controller.snapshot(io);
    const address = try Io.net.IpAddress.parse("2001:db8::1", 0);
    try std.testing.expectError(error.TooManyIpFilterRanges, controller.ban(io, address));
    try std.testing.expectEqualDeep(saved, controller.snapshot(io));
    try std.testing.expectEqualDeep(saved, try controller.ban(
        io,
        try Io.net.IpAddress.parse("::2", 0),
    ));
}

const ReplacementReader = struct {
    controller: *Controller,
    address: Io.net.IpAddress,

    fn run(self: ReplacementReader, io: Io) !void {
        for (0..1000) |_| try std.testing.expect(!self.controller.allows(io, self.address));
    }
};

test "IP filter controller: concurrent readers retain complete policies during replacement" {
    const io = testing_io;
    const controller = try std.testing.allocator.create(Controller);
    defer std.testing.allocator.destroy(controller);
    in_place.assign_defaults(@TypeOf(controller.*), controller);
    const address = try Io.net.IpAddress.parse("192.0.2.7", 0);
    const point = try filter.Range.addresses(address, address);
    const subnet = try filter.Range.subnet(address, 24);
    _ = try controller.configure(io, &.{point});
    var future = try io.concurrent(ReplacementReader.run, .{
        ReplacementReader{ .controller = controller, .address = address }, io,
    });
    defer future.cancel(io) catch {};
    for (0..100) |index| {
        _ = try controller.configure(io, if (index % 2 == 0) &.{subnet} else &.{point});
    }
    try future.await(io);
    const result = controller.snapshot(io);
    try std.testing.expectEqual(@as(u64, 101), result.revision);
    try std.testing.expectEqual(@as(u64, 1000), result.denied_checks);
}

const TestShutdown = struct {
    var calls: u32 = 0;
    var fail: bool = false;

    fn shutdown(
        _: ?*anyopaque,
        _: Io.net.Socket.Handle,
        how: Io.net.ShutdownHow,
    ) Io.net.ShutdownError!void {
        if (how != .both) return error.Unexpected;
        calls += 1;
        if (fail) return error.SystemResources;
    }

    fn stream(handle_value: u32) Io.net.Stream {
        const handle = @import("fake_socket.zig").handle(handle_value);
        return .{ .socket = .{ .handle = handle, .address = .{ .ip4 = .loopback(1234) } } };
    }
};

test "IP filter controller: mapped peers cannot bypass IPv4 admission or active TCP denial" {
    var vtable = testing_io.vtable.*;
    vtable.netShutdown = TestShutdown.shutdown;
    const io: Io = .{ .userdata = testing_io.userdata, .vtable = &vtable };
    TestShutdown.calls = 0;
    TestShutdown.fail = false;
    const controller = try std.testing.allocator.create(Controller);
    defer std.testing.allocator.destroy(controller);
    in_place.assign_defaults(@TypeOf(controller.*), controller);
    const ipv4 = try Io.net.IpAddress.parse("192.0.2.7", 6881);
    const mapped = try Io.net.IpAddress.parse("::ffff:192.0.2.7", 6881);
    const lease = try controller.register_tcp(io, .{
        .stream = TestShutdown.stream(25),
        .peer_address = mapped,
    });
    defer lease.release();
    const blocked = try controller.ban_peer(io, ipv4);
    try std.testing.expectEqual(@as(u32, 1), TestShutdown.calls);
    try std.testing.expectError(error.IpAddressBlocked, lease.check());
    try std.testing.expectError(error.IpAddressBlocked, controller.require_peer(io, mapped));
    try std.testing.expectError(error.IpAddressBlocked, controller.register_tcp(io, .{
        .stream = TestShutdown.stream(26),
        .peer_address = mapped,
    }));
    try std.testing.expectEqual(blocked.revision, (try controller.ban_peer(io, mapped)).revision);
    try std.testing.expect(controller.allows(io, mapped));
}

test "IP filter controller: TCP leases use remote identity and never revive after clear" {
    var vtable = testing_io.vtable.*;
    vtable.netShutdown = TestShutdown.shutdown;
    const io: Io = .{ .userdata = testing_io.userdata, .vtable = &vtable };
    TestShutdown.calls = 0;
    TestShutdown.fail = false;
    const controller = try std.testing.allocator.create(Controller);
    defer std.testing.allocator.destroy(controller);
    in_place.assign_defaults(@TypeOf(controller.*), controller);
    const remote = try Io.net.IpAddress.parse("192.0.2.7", 6881);
    const first = try controller.register_tcp(io, .{
        .stream = TestShutdown.stream(23),
        .peer_address = remote,
    });
    _ = try controller.ban(io, .{ .ip4 = .loopback(0) });
    try first.check();
    try std.testing.expectEqual(@as(u32, 0), TestShutdown.calls);
    _ = try controller.ban(io, remote);
    try std.testing.expectEqual(@as(u32, 1), TestShutdown.calls);
    try std.testing.expectError(error.IpAddressBlocked, first.check());
    _ = try controller.configure(io, &.{});
    try std.testing.expectError(error.IpAddressBlocked, first.check());
    try std.testing.expectEqual(@as(u32, 1), TestShutdown.calls);
    first.release();
    const next = try controller.register_tcp(io, .{
        .stream = TestShutdown.stream(23),
        .peer_address = remote,
    });
    first.release();
    try std.testing.expectError(error.InvalidIpFilterLease, first.check());
    try next.check();
    next.release();
    try std.testing.expectEqual(@as(u32, 0), controller.snapshot(io).tcp_connections);
}

test "IP filter controller: allowed TCP lease checks never take the controller mutex" {
    const io = testing_io;
    const controller = try std.testing.allocator.create(Controller);
    defer std.testing.allocator.destroy(controller);
    in_place.assign_defaults(@TypeOf(controller.*), controller);
    const lease = try controller.register_tcp(io, .{
        .stream = TestShutdown.stream(31),
        .peer_address = try Io.net.IpAddress.parse("192.0.2.7", 6881),
    });
    try std.testing.expect(controller.mutex.tryLock());
    const allowed = lease.check();
    var stale = lease;
    stale.generation +%= 1;
    const refused = stale.check();
    controller.mutex.unlock(io);
    try allowed;
    try std.testing.expectError(error.InvalidIpFilterLease, refused);
    lease.release();
    try std.testing.expectError(error.InvalidIpFilterLease, lease.check());
}

test "IP filter controller: failed TCP shutdown remains denied and a repeated ban retries" {
    var vtable = testing_io.vtable.*;
    vtable.netShutdown = TestShutdown.shutdown;
    const io: Io = .{ .userdata = testing_io.userdata, .vtable = &vtable };
    TestShutdown.calls = 0;
    TestShutdown.fail = true;
    defer TestShutdown.fail = false;
    const controller = try std.testing.allocator.create(Controller);
    defer std.testing.allocator.destroy(controller);
    in_place.assign_defaults(@TypeOf(controller.*), controller);
    const remote = try Io.net.IpAddress.parse("192.0.2.7", 6881);
    const lease = try controller.register_tcp(io, .{
        .stream = TestShutdown.stream(24),
        .peer_address = remote,
    });
    defer lease.release();
    const failed = try controller.ban(io, remote);
    try std.testing.expectEqual(@as(u32, 1), failed.pending_tcp_shutdowns);
    try std.testing.expectEqual(@as(u64, 1), failed.tcp_shutdown_failures);
    try std.testing.expectEqual(error.SystemResources, failed.last_tcp_shutdown_failure.?);
    try std.testing.expectError(error.IpAddressBlocked, lease.check());
    TestShutdown.fail = false;
    const retried = try controller.ban(io, remote);
    try std.testing.expectEqual(failed.revision, retried.revision);
    try std.testing.expectEqual(@as(u32, 0), retried.pending_tcp_shutdowns);
    try std.testing.expectEqual(@as(u64, 2), retried.tcp_shutdown_attempts);
    try std.testing.expectEqual(@as(u64, 1), retried.tcp_shutdown_failures);
    try std.testing.expectEqual(@as(u32, 2), TestShutdown.calls);
}

test "IP filter controller: TCP capacity duplicate and stale tokens preserve other owners" {
    const io = testing_io;
    const controller = try std.testing.allocator.create(Controller);
    defer std.testing.allocator.destroy(controller);
    in_place.assign_defaults(@TypeOf(controller.*), controller);
    var leases: [tcp_connections_max]TcpLease = undefined;
    for (&leases, 0..) |*lease, index| lease.* = try controller.register_tcp(io, .{
        .stream = TestShutdown.stream(@intCast(100 + index)),
        .peer_address = .{ .ip4 = .loopback(6881) },
    });
    const next: TcpRegistration = .{
        .stream = TestShutdown.stream(100 + tcp_connections_max),
        .peer_address = Io.net.IpAddress{ .ip4 = .loopback(6881) },
    };
    try std.testing.expectError(
        error.ConnectionCapacityExceeded,
        controller.register_tcp(io, next),
    );
    try std.testing.expectError(error.DuplicateIpFilterConnection, controller.register_tcp(io, .{
        .stream = TestShutdown.stream(100),
        .peer_address = .{ .ip4 = .loopback(6881) },
    }));
    var stale = leases[0];
    stale.index = std.math.maxInt(u16);
    stale.release();
    try std.testing.expectError(error.InvalidIpFilterLease, stale.check());
    controller.tcp_generation = std.math.maxInt(u64);
    try std.testing.expectError(error.GenerationExhausted, controller.register_tcp(io, next));
    try std.testing.expectEqual(
        @as(u32, tcp_connections_max),
        controller.snapshot(io).tcp_connections,
    );
    for (leases) |lease| lease.release();
}

test "IP filter controller: TCP slots grow on demand and released slots are reused" {
    const io = testing_io;
    const controller = try std.testing.allocator.create(Controller);
    defer std.testing.allocator.destroy(controller);
    in_place.assign_defaults(@TypeOf(controller.*), controller);
    try std.testing.expectEqual(@as(u16, 0), controller.tcp_connections_used.load(.monotonic));
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(6881) };
    const first = try controller.register_tcp(io, .{
        .stream = TestShutdown.stream(100),
        .peer_address = address,
    });
    const second = try controller.register_tcp(io, .{
        .stream = TestShutdown.stream(101),
        .peer_address = address,
    });
    try std.testing.expectEqual(@as(u16, 2), controller.tcp_connections_used.load(.monotonic));
    first.release();
    const third = try controller.register_tcp(io, .{
        .stream = TestShutdown.stream(102),
        .peer_address = address,
    });
    try std.testing.expectEqual(first.index, third.index);
    try std.testing.expectEqual(@as(u16, 2), controller.tcp_connections_used.load(.monotonic));
    try std.testing.expectError(error.InvalidIpFilterLease, first.check());
    try std.testing.expectEqual(@as(u32, 2), controller.snapshot(io).tcp_connections);
    second.release();
    third.release();
}

test "IP filter controller: flagged rules and outgoing port filter publish atomically" {
    const io = testing_io;
    const controller = try std.testing.allocator.create(Controller);
    defer std.testing.allocator.destroy(controller);
    in_place.assign_defaults(@TypeOf(controller.*), controller);
    const workspace = try std.testing.allocator.create(rules.Workspace);
    defer std.testing.allocator.destroy(workspace);
    try std.testing.expect(!controller.enforcing(io));
    const first: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 10, 0, 0, 0 }, .port = 0 } };
    const last: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 10, 0, 0, 255 }, .port = 0 } };
    const hole: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 10, 0, 0, 7 }, .port = 0 } };
    const status = try controller.configure_rules(io, &.{
        .{ .first = first, .last = last, .flags = rules.flag_blocked },
        .{ .first = hole, .last = hole, .flags = 0 },
    }, workspace);
    try std.testing.expectEqual(@as(u32, 2), status.ranges_count);
    try std.testing.expect(controller.enforcing(io));
    const peer: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 10, 0, 0, 7 }, .port = 25 } };
    try controller.require_peer(io, peer);
    const ports = try controller.configure_ports(io, &.{.{ .first = 1, .last = 1023, .flags = 1 }});
    try std.testing.expectEqual(@as(u32, 1), ports.port_rules_count);
    try std.testing.expectError(error.PortBlocked, controller.require_peer(io, peer));
    try std.testing.expectEqual(@as(u64, 1), controller.snapshot(io).denied_ports);
    const blocked: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 10, 0, 0, 8 }, .port = 6881 } };
    try std.testing.expectError(error.IpAddressBlocked, controller.require_peer(io, blocked));
    const revision = controller.snapshot(io).revision;
    try std.testing.expectError(error.InvalidPortFilterFlags, controller.configure_ports(
        io,
        &.{.{ .first = 1, .last = 2, .flags = 8 }},
    ));
    try std.testing.expectEqual(revision, controller.snapshot(io).revision);
}
