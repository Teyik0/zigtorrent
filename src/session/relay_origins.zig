const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const ip_filter = @import("../net/ip_filter.zig");
const ip_filter_controller = @import("../net/ip_filter_controller.zig");
const in_place = @import("../io/in_place.zig");

pub const entries_max = 128;

pub const Transport = enum(u8) { utp, ssl, i2p, rtc };

pub const Flags = packed struct(u8) {
    encrypted: bool = false,
    incoming: bool = true,
    padding: u6 = 0,
};

pub const Origin = struct {
    address: ?Io.net.IpAddress,
    transport: Transport,
    flags: Flags = .{},
    ssl_info_hash: ?[20]u8 = null,
};

pub fn admits_ssl_peer(origin: ?Origin, ssl_torrent_hash: ?[20]u8) bool {
    const required = ssl_torrent_hash orelse return true;
    const value = origin orelse return false;
    if (value.transport != .ssl) return false;
    const matched = value.ssl_info_hash orelse return false;
    return std.mem.eql(u8, &matched, &required);
}

pub const Ticket = struct { owner: *Table, index: u16, generation: u32 };

const Entry = struct {
    source: ?Io.net.IpAddress = null,
    origin: Origin = .{ .address = null, .transport = .utp },
    generation: u32 = 0,
};

pub const Snapshot = struct {
    active: u32 = 0,
    published: u64 = 0,
    resolved: u64 = 0,
    refused: u64 = 0,
};

pub const Table = struct {
    mutex: Io.Mutex = .init,
    entries: [entries_max]Entry = undefined,
    entries_used: u16 = 0,
    generation: u32 = 0,
    counters: Snapshot = .{},

    pub fn publish(
        self: *Table,
        io: Io,
        source: Io.net.IpAddress,
        origin: Origin,
    ) !Ticket {
        if (is_unspecified(source) or source.getPort() == 0) return error.InvalidRelayOrigin;
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const index = self.find_locked(source) orelse self.vacant_locked() orelse
            return error.RelayOriginsFull;
        if (self.generation == std.math.maxInt(u32)) return error.GenerationExhausted;
        self.generation += 1;
        self.entries[index] = .{
            .source = source,
            .origin = origin,
            .generation = self.generation,
        };
        self.entries_used = @max(self.entries_used, @as(u16, @intCast(index + 1)));
        self.counters.published +|= 1;
        return .{ .owner = self, .index = @intCast(index), .generation = self.generation };
    }

    pub fn retract(self: *Table, io: Io, ticket: Ticket) void {
        std.debug.assert(ticket.owner == self);
        if (ticket.index >= self.entries_used) return;
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const entry = &self.entries[ticket.index];
        if (entry.generation != ticket.generation) return;
        entry.* = .{};
    }

    pub fn lookup(self: *Table, io: Io, source: Io.net.IpAddress) ?Origin {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const index = self.find_locked(source) orelse return null;
        self.counters.resolved +|= 1;
        return self.entries[index].origin;
    }

    pub fn snapshot(self: *Table, io: Io) Snapshot {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        var result = self.counters;
        result.active = 0;
        for (self.used()) |entry| result.active += @intFromBool(entry.source != null);
        return result;
    }

    pub fn record_refusal(self: *Table, io: Io) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.counters.refused +|= 1;
    }

    fn used(self: *const Table) []const Entry {
        return self.entries[0..self.entries_used];
    }

    fn find_locked(self: *const Table, source: Io.net.IpAddress) ?usize {
        for (self.used(), 0..) |entry, index| {
            const key = entry.source orelse continue;
            if (key.eql(&source)) return index;
        }
        return null;
    }

    fn vacant_locked(self: *const Table) ?usize {
        for (self.used(), 0..) |entry, index| if (entry.source == null) return index;
        if (self.entries_used == entries_max) return null;
        return self.entries_used;
    }
};

pub const Publisher = struct {
    table: ?*Table = null,
    peer_filter: ?*ip_filter_controller.Controller = null,

    pub fn admit(self: Publisher, io: Io, address: ?Io.net.IpAddress) !void {
        const filter = self.peer_filter orelse return;
        const remote = address orelse return;
        filter.require(io, ip_filter.peer_address(remote)) catch |err| {
            if (self.table) |table| table.record_refusal(io);
            return err;
        };
    }

    pub fn publish(
        self: Publisher,
        io: Io,
        local: Io.net.Stream,
        target: Io.net.IpAddress,
        origin: Origin,
    ) !?Ticket {
        const table = self.table orelse return null;
        return try table.publish(io, local_source(local.socket.address, target), origin);
    }
};

fn local_source(local: Io.net.IpAddress, target: Io.net.IpAddress) Io.net.IpAddress {
    if (!is_unspecified(local)) return local;
    var source = listener_target(target);
    source.setPort(local.getPort());
    return source;
}

fn is_unspecified(address: Io.net.IpAddress) bool {
    return switch (address) {
        .ip4 => |value| std.mem.allEqual(u8, &value.bytes, 0),
        .ip6 => |value| std.mem.allEqual(u8, &value.bytes, 0),
    };
}

pub fn listener_target(listener: Io.net.IpAddress) Io.net.IpAddress {
    if (!is_unspecified(listener)) return listener;
    return switch (listener) {
        .ip4 => |value| .{ .ip4 = .loopback(value.port) },
        .ip6 => |value| .{ .ip6 = .loopback(value.port) },
    };
}

pub fn retract(io: Io, ticket: ?Ticket) void {
    const value = ticket orelse return;
    value.owner.retract(io, value);
}

pub fn is_loopback(address: Io.net.IpAddress) bool {
    return switch (address) {
        .ip4 => |value| value.bytes[0] == 127,
        .ip6 => |value| loopback6(value.bytes),
    };
}

fn loopback6(bytes: [16]u8) bool {
    const one: [16]u8 = .{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1 };
    if (std.mem.eql(u8, &bytes, &one)) return true;
    const mapped_prefix: [12]u8 = .{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff };
    return std.mem.eql(u8, bytes[0..12], &mapped_prefix) and bytes[12] == 127;
}

test "relay origins: publish lookup retract and stale tickets are keyed by local source" {
    const io = testing_io;
    const table = try std.testing.allocator.create(Table);
    defer std.testing.allocator.destroy(table);
    in_place.assign_defaults(Table, table);
    const real: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 203, 0, 113, 7 }, .port = 6881 } };
    const source: Io.net.IpAddress = .{ .ip4 = .loopback(40001) };
    const ticket = try table.publish(io, source, .{ .address = real, .transport = .utp });
    const found = table.lookup(io, source).?;
    try std.testing.expect(found.address.?.eql(&real));
    try std.testing.expectEqual(Transport.utp, found.transport);
    try std.testing.expect(table.lookup(io, .{ .ip4 = .loopback(40002) }) == null);
    const remote: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 10, 0, 0, 1 }, .port = 40001 } };
    try std.testing.expect(table.lookup(io, remote) == null);
    const replacement = try table.publish(io, source, .{ .address = null, .transport = .i2p });
    table.retract(io, ticket);
    try std.testing.expectEqual(Transport.i2p, table.lookup(io, source).?.transport);
    table.retract(io, replacement);
    try std.testing.expect(table.lookup(io, source) == null);
    try std.testing.expectEqual(@as(u16, 1), table.entries_used);
    const again = try table.publish(io, .{ .ip4 = .loopback(40003) }, .{
        .address = real,
        .transport = .utp,
    });
    try std.testing.expectEqual(@as(u16, 0), again.index);
    try std.testing.expectEqual(@as(u16, 1), table.entries_used);
    table.retract(io, again);
    try std.testing.expectError(
        error.InvalidRelayOrigin,
        table.publish(io, .{ .ip4 = .unspecified(40001) }, .{
            .address = real,
            .transport = .ssl,
        }),
    );
    try std.testing.expectEqual(@as(u32, 0), table.snapshot(io).active);
}

test "relay origins: capacity is bounded and the filter refuses blocked real addresses" {
    const io = testing_io;
    const table = try std.testing.allocator.create(Table);
    defer std.testing.allocator.destroy(table);
    in_place.assign_defaults(Table, table);
    for (0..entries_max) |index| _ = try table.publish(io, .{
        .ip4 = .loopback(@intCast(20000 + index)),
    }, .{ .address = null, .transport = .rtc });
    try std.testing.expectError(error.RelayOriginsFull, table.publish(io, .{
        .ip4 = .loopback(30000),
    }, .{ .address = null, .transport = .rtc }));
    const controller = try std.testing.allocator.create(ip_filter_controller.Controller);
    defer std.testing.allocator.destroy(controller);
    in_place.assign_defaults(ip_filter_controller.Controller, controller);
    const banned: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 198, 51, 100, 4 }, .port = 1 } };
    _ = try controller.ban_peer(io, banned);
    const publisher: Publisher = .{ .table = table, .peer_filter = controller };
    try std.testing.expectError(error.IpAddressBlocked, publisher.admit(io, banned));
    try publisher.admit(io, .{ .ip4 = .{ .bytes = .{ 198, 51, 100, 5 }, .port = 1 } });
    try publisher.admit(io, null);
    try std.testing.expectEqual(@as(u64, 1), table.snapshot(io).refused);
}

test "relay origins: a wildcard local address from a Windows connect keys its target host" {
    const io = testing_io;
    const table = try std.testing.allocator.create(Table);
    defer std.testing.allocator.destroy(table);
    in_place.assign_defaults(Table, table);
    const publisher: Publisher = .{ .table = table };
    const real: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 203, 0, 113, 7 }, .port = 6881 } };
    const wildcard4: Io.net.Stream = .{ .socket = .{
        .handle = undefined,
        .address = .{ .ip4 = .unspecified(41001) },
    } };
    const ticket4 = try publisher.publish(io, wildcard4, .{ .ip4 = .loopback(9) }, .{
        .address = real,
        .transport = .utp,
    });
    defer retract(io, ticket4);
    try std.testing.expect(table.lookup(io, .{ .ip4 = .loopback(41001) }).?.address.?.eql(&real));
    const wildcard6: Io.net.Stream = .{ .socket = .{
        .handle = undefined,
        .address = .{ .ip6 = .unspecified(41002) },
    } };
    const ticket6 = try publisher.publish(io, wildcard6, .{ .ip6 = .loopback(9) }, .{
        .address = null,
        .transport = .rtc,
    });
    defer retract(io, ticket6);
    const found6 = table.lookup(io, .{ .ip6 = .loopback(41002) }).?;
    try std.testing.expectEqual(Transport.rtc, found6.transport);
    try std.testing.expect(table.lookup(io, .{ .ip4 = .loopback(41002) }) == null);
    const bound: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 10, 0, 0, 1 }, .port = 9 } };
    const wildcard_bound: Io.net.Stream = .{ .socket = .{
        .handle = undefined,
        .address = .{ .ip4 = .unspecified(41003) },
    } };
    const bound_ticket = try publisher.publish(io, wildcard_bound, bound, .{
        .address = real,
        .transport = .utp,
    });
    defer retract(io, bound_ticket);
    var bound_source = bound;
    bound_source.setPort(41003);
    try std.testing.expect(table.lookup(io, bound_source).?.address.?.eql(&real));
    try std.testing.expect(table.lookup(io, .{ .ip4 = .loopback(41003) }) == null);
    const unbound: Io.net.Stream = .{ .socket = .{
        .handle = undefined,
        .address = .{ .ip4 = .unspecified(0) },
    } };
    try std.testing.expectError(
        error.InvalidRelayOrigin,
        publisher.publish(io, unbound, bound, .{ .address = real, .transport = .utp }),
    );
}

test "relay origins: a relay reaches a wildcard listener on loopback and others where bound" {
    const wildcard4 = listener_target(.{ .ip4 = .unspecified(6881) });
    try std.testing.expect(wildcard4.eql(&.{ .ip4 = .loopback(6881) }));
    const wildcard6 = listener_target(.{ .ip6 = .unspecified(6881) });
    try std.testing.expect(wildcard6.eql(&.{ .ip6 = .loopback(6881) }));
    const bound: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 10, 0, 0, 1 }, .port = 6881 } };
    try std.testing.expect(listener_target(bound).eql(&bound));
}

test "relay origins: SSL torrents admit only TLS origins routed to the same torrent" {
    const hash: [20]u8 = @splat(7);
    const other: [20]u8 = @splat(8);
    const real: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 203, 0, 113, 9 }, .port = 1 } };
    const tls: Origin = .{ .address = real, .transport = .ssl, .ssl_info_hash = hash };
    try std.testing.expect(admits_ssl_peer(tls, hash));
    try std.testing.expect(!admits_ssl_peer(tls, other));
    try std.testing.expect(!admits_ssl_peer(null, hash));
    try std.testing.expect(!admits_ssl_peer(.{ .address = real, .transport = .utp }, hash));
    try std.testing.expect(admits_ssl_peer(null, null));
}
