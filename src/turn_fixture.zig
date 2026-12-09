const std = @import("std");
const testing_io = @import("io/testing.zig").io();
const stun = @import("net/stun/packet.zig");
const wire = @import("net/turn/wire.zig");
const turn = @import("net/turn/client.zig");
const in_place = @import("io/in_place.zig");
const Io = std.Io;

pub const allocations_max = 8;
pub const permissions_max = 16;
pub const datagram_bytes_max = 2048;
pub const lifetime_secs = 600;
pub const realm = "zigtorrent.fixture";
pub const nonce = "fixture-nonce-1";

const kind_error = 0x0009;
const kind_lifetime = 0x000d;
const kind_peer = 0x0012;
const kind_data = 0x0013;
const kind_realm = 0x0014;
const kind_nonce = 0x0015;
const kind_relayed = 0x0016;
const kind_mapped = 0x0020;

pub const Counters = struct {
    challenges: std.atomic.Value(u32) = .init(0),
    allocations: std.atomic.Value(u32) = .init(0),
    permissions: std.atomic.Value(u32) = .init(0),
    rejected: std.atomic.Value(u32) = .init(0),
    relayed_out: std.atomic.Value(u64) = .init(0),
    relayed_in: std.atomic.Value(u64) = .init(0),
};

const Allocation = struct {
    server: *Server = undefined,
    client: Io.net.IpAddress = undefined,
    relay: Io.net.Socket = undefined,
    permissions: [permissions_max]Io.net.IpAddress = undefined,
    permissions_len: u8 = 0,
    active: bool = false,
    input: [datagram_bytes_max]u8 = undefined,
    output: [datagram_bytes_max]u8 = undefined,
};

pub const Server = struct {
    io: Io = undefined,
    control: Io.net.Socket = undefined,
    key: [16]u8 = undefined,
    group: Io.Group = .init,
    lock: Io.Mutex = .init,
    allocations: [allocations_max]Allocation = @splat(.{}),
    allocations_len: u8 = 0,
    counters: Counters = .{},
    running: bool = false,
    input: [datagram_bytes_max]u8 = undefined,
    output: [datagram_bytes_max]u8 = undefined,
    attributes: [stun.attributes_max]stun.Attribute = undefined,

    pub fn init(self: *Server, io: Io, credentials: wire.Credentials) !void {
        const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        const key = try wire.long_term_key(credentials, realm);
        in_place.assign_defaults(Server, self);
        self.io = io;
        self.key = key;
        self.control = try loopback.bind(io, .{ .mode = .dgram, .protocol = .udp });
    }

    pub fn start(self: *Server) !void {
        try self.group.concurrent(self.io, control_loop, .{self});
        self.running = true;
    }

    pub fn stop(self: *Server) void {
        if (self.running) self.group.cancel(self.io);
        self.running = false;
        for (self.allocations[0..self.allocations_len]) |*allocation| {
            allocation.relay.close(self.io);
        }
        self.allocations_len = 0;
        self.control.close(self.io);
    }

    pub fn address(self: *const Server) Io.net.IpAddress {
        return self.control.address;
    }

    fn handle(self: *Server, from: Io.net.IpAddress, bytes: []const u8) !void {
        const method = try stun.message_method(bytes);
        const message = try stun.parse_method(bytes, &self.attributes, method);
        if (message.header.class == .indication) {
            if (method != .send) return error.FixtureUnexpectedIndication;
            return self.relay_send(from, message);
        }
        if (message.header.class != .request) return error.FixtureUnexpectedClass;
        const checked = message.verify(.{
            .key = &self.key,
            .fingerprint_required = false,
        }) catch return self.challenge(from, message.header.transaction, method);
        switch (method) {
            .allocate => try self.allocate(from, checked),
            .refresh => try self.refresh(from, checked),
            .create_permission => try self.permit(from, checked),
            else => return error.FixtureUnsupportedMethod,
        }
    }

    fn challenge(
        self: *Server,
        destination: Io.net.IpAddress,
        transaction: [12]u8,
        method: stun.Method,
    ) !void {
        _ = self.counters.challenges.fetchAdd(1, .release);
        const bytes = try stun.encode_method(.{
            .header = .{ .class = .failure, .transaction = transaction },
            .attributes = &.{
                .{ .kind = kind_error, .value = &.{ 0, 0, 4, 1 } },
                .{ .kind = kind_realm, .value = realm },
                .{ .kind = kind_nonce, .value = nonce },
            },
        }, method, &self.output);
        try self.send_control(destination, bytes);
    }

    fn allocate(self: *Server, from: Io.net.IpAddress, checked: stun.Checked) !void {
        const allocation = try self.allocation_for(from);
        const transaction = checked.message.header.transaction;
        var relayed: [20]u8 = undefined;
        var mapped: [20]u8 = undefined;
        var lifetime: [4]u8 = undefined;
        std.mem.writeInt(u32, &lifetime, lifetime_secs, .big);
        const bytes = try stun.encode_method(.{
            .header = .{ .class = .success, .transaction = transaction },
            .attributes = &.{
                .{
                    .kind = kind_relayed,
                    .value = try stun.encode_xor_address(
                        allocation.relay.address,
                        transaction,
                        &relayed,
                    ),
                },
                .{
                    .kind = kind_mapped,
                    .value = try stun.encode_xor_address(from, transaction, &mapped),
                },
                .{ .kind = kind_lifetime, .value = &lifetime },
            },
            .key = &self.key,
        }, .allocate, &self.output);
        try self.send_control(from, bytes);
    }

    fn allocation_for(self: *Server, client: Io.net.IpAddress) !*Allocation {
        if (self.find(client)) |existing| return existing;
        if (self.allocations_len == allocations_max) return error.FixtureAllocationsFull;
        const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        const relay = try loopback.bind(self.io, .{ .mode = .dgram, .protocol = .udp });
        errdefer relay.close(self.io);
        const allocation = &self.allocations[self.allocations_len];
        in_place.assign_defaults(Allocation, allocation);
        allocation.server = self;
        allocation.client = client;
        allocation.relay = relay;
        allocation.active = true;
        try self.group.concurrent(self.io, relay_loop, .{allocation});
        self.allocations_len += 1;
        _ = self.counters.allocations.fetchAdd(1, .release);
        return allocation;
    }

    fn refresh(self: *Server, from: Io.net.IpAddress, checked: stun.Checked) !void {
        const allocation = self.find(from) orelse return error.FixtureAllocationMissing;
        var lifetime: [4]u8 = undefined;
        std.mem.writeInt(u32, &lifetime, lifetime_secs, .big);
        if (checked.find(kind_lifetime)) |requested| {
            if (requested.len != 4) return error.FixtureInvalidLifetime;
            @memcpy(&lifetime, requested[0..4]);
        }
        if (std.mem.readInt(u32, &lifetime, .big) == 0) {
            try self.lock.lock(self.io);
            defer self.lock.unlock(self.io);
            allocation.active = false;
        }
        const bytes = try stun.encode_method(.{
            .header = .{ .class = .success, .transaction = checked.message.header.transaction },
            .attributes = &.{.{ .kind = kind_lifetime, .value = &lifetime }},
            .key = &self.key,
        }, .refresh, &self.output);
        try self.send_control(from, bytes);
    }

    fn permit(self: *Server, from: Io.net.IpAddress, checked: stun.Checked) !void {
        const allocation = self.find(from) orelse return error.FixtureAllocationMissing;
        const transaction = checked.message.header.transaction;
        for (checked.attributes) |attribute| {
            if (attribute.kind != kind_peer) continue;
            const peer = try stun.decode_xor_address(checked.message.value(attribute), transaction);
            try self.add_permission(allocation, peer);
        }
        const bytes = try stun.encode_method(.{
            .header = .{ .class = .success, .transaction = transaction },
            .attributes = &.{},
            .key = &self.key,
        }, .create_permission, &self.output);
        try self.send_control(from, bytes);
    }

    fn add_permission(self: *Server, allocation: *Allocation, peer: Io.net.IpAddress) !void {
        try self.lock.lock(self.io);
        defer self.lock.unlock(self.io);
        for (allocation.permissions[0..allocation.permissions_len]) |existing| {
            if (same_ip(existing, peer)) return;
        }
        if (allocation.permissions_len == permissions_max) return error.FixturePermissionsFull;
        allocation.permissions[allocation.permissions_len] = peer;
        allocation.permissions_len += 1;
        _ = self.counters.permissions.fetchAdd(1, .release);
    }

    fn relay_send(self: *Server, from: Io.net.IpAddress, message: stun.Message) !void {
        const allocation = self.find(from) orelse return error.FixtureAllocationMissing;
        const checked = try message.verify(.{
            .integrity_required = false,
            .fingerprint_required = false,
        });
        const encoded = checked.find(kind_peer) orelse return error.FixturePeerMissing;
        const peer = try stun.decode_xor_address(encoded, message.header.transaction);
        const data = checked.find(kind_data) orelse return error.FixtureDataMissing;
        if (!self.permitted(allocation, peer)) return error.FixturePermissionMissing;
        try allocation.relay.sendTimeout(self.io, &peer, data, .none);
        _ = self.counters.relayed_out.fetchAdd(1, .release);
    }

    fn permitted(self: *Server, allocation: *Allocation, peer: Io.net.IpAddress) bool {
        self.lock.lockUncancelable(self.io);
        defer self.lock.unlock(self.io);
        if (!allocation.active) return false;
        for (allocation.permissions[0..allocation.permissions_len]) |existing| {
            if (same_ip(existing, peer)) return true;
        }
        return false;
    }

    fn find(self: *Server, client: Io.net.IpAddress) ?*Allocation {
        for (self.allocations[0..self.allocations_len]) |*allocation| {
            if (allocation.client.eql(&client)) return allocation;
        }
        return null;
    }

    fn send_control(self: *Server, destination: Io.net.IpAddress, bytes: []const u8) !void {
        try self.control.sendTimeout(self.io, &destination, bytes, .none);
    }
};

fn control_loop(server: *Server) Io.Cancelable!void {
    while (true) {
        const packet = server.control.receiveTimeout(server.io, &server.input, .none) catch |err| {
            if (err == error.Canceled) return error.Canceled;
            continue;
        };
        server.handle(packet.from, packet.data) catch |err| {
            if (err == error.Canceled) return error.Canceled;
            _ = server.counters.rejected.fetchAdd(1, .release);
        };
    }
}

fn relay_loop(allocation: *Allocation) Io.Cancelable!void {
    const server = allocation.server;
    while (true) {
        const input = &allocation.input;
        const packet = allocation.relay.receiveTimeout(server.io, input, .none) catch |err| {
            if (err == error.Canceled) return error.Canceled;
            continue;
        };
        relay_receive(allocation, packet.from, packet.data) catch |err| {
            if (err == error.Canceled) return error.Canceled;
            _ = server.counters.rejected.fetchAdd(1, .release);
        };
    }
}

fn relay_receive(allocation: *Allocation, from: Io.net.IpAddress, bytes: []const u8) !void {
    const server = allocation.server;
    if (!server.permitted(allocation, from)) return error.FixturePermissionMissing;
    var transaction: [12]u8 = undefined;
    server.io.random(&transaction);
    var peer: [20]u8 = undefined;
    const encoded = try stun.encode_method(.{
        .header = .{ .class = .indication, .transaction = transaction },
        .attributes = &.{
            .{ .kind = kind_peer, .value = try stun.encode_xor_address(from, transaction, &peer) },
            .{ .kind = kind_data, .value = bytes },
        },
    }, .data, &allocation.output);
    try server.control.sendTimeout(server.io, &allocation.client, encoded, .none);
    _ = server.counters.relayed_in.fetchAdd(1, .release);
}

fn same_ip(first: Io.net.IpAddress, second: Io.net.IpAddress) bool {
    return switch (first) {
        .ip4 => |value| second == .ip4 and std.mem.eql(u8, &value.bytes, &second.ip4.bytes),
        .ip6 => |value| second == .ip6 and std.mem.eql(u8, &value.bytes, &second.ip6.bytes),
    };
}

const Probe = struct {
    client: turn.Client,
    socket: Io.net.Socket,
    input: [datagram_bytes_max]u8 = undefined,
    output: [datagram_bytes_max]u8 = undefined,

    fn run(self: *Probe, io: Io) !void {
        for (0..400) |_| {
            const now: u64 = @intCast(Io.Clock.awake.now(io).toMilliseconds());
            if (try self.client.poll(now, &self.output)) |datagram| {
                try self.socket.sendTimeout(io, &datagram.destination, datagram.bytes, .none);
            }
            if (self.client.state == .active) return;
            const packet = self.socket.receiveTimeout(io, &self.input, .{ .duration = .{
                .clock = .awake,
                .raw = .fromMilliseconds(10),
            } }) catch |err| {
                if (err == error.Timeout) continue;
                return err;
            };
            const later: u64 = @intCast(Io.Clock.awake.now(io).toMilliseconds());
            _ = self.client.receive(.{
                .source = packet.from,
                .bytes = packet.data,
                .now_ms = later,
            }) catch |err| {
                if (self.client.failure != null) return err;
                continue;
            };
        }
        return error.Timeout;
    }
};

fn probe_allocation(server: *Server, password: []const u8) !wire.Allocation {
    const io = testing_io;
    const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const socket = try loopback.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer socket.close(io);
    var probe: Probe = .{ .socket = socket, .client = try turn.Client.init(.{
        .server = server.address(),
        .family = .ip4,
        .credentials = .{ .username = "user", .password = password },
        .seed = @splat(7),
        .now_ms = @intCast(Io.Clock.awake.now(io).toMilliseconds()),
        .connect_timeout_ms = 2000,
    }) };
    defer probe.client.abort();
    try probe.run(io);
    return probe.client.allocation orelse error.TurnNotAllocated;
}

test "TURN fixture: long-term credentials allocate a loopback relay and reject bad keys" {
    const io = testing_io;
    const server = try std.testing.allocator.create(Server);
    defer std.testing.allocator.destroy(server);
    try server.init(io, .{ .username = "user", .password = "secret" });
    try server.start();
    defer server.stop();
    const allocation = try probe_allocation(server, "secret");
    try std.testing.expect(allocation.relayed.getPort() != server.address().getPort());
    try std.testing.expectEqual(@as(u32, lifetime_secs), allocation.lifetime_secs);
    try std.testing.expectEqual(@as(u32, 1), server.counters.allocations.load(.acquire));
    if (probe_allocation(server, "wrong")) |_| return error.TestUnexpectedResult else |_| {}
    try std.testing.expectEqual(@as(u32, 1), server.counters.allocations.load(.acquire));
}
