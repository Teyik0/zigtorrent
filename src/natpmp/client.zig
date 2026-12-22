const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const wire = @import("message.zig");
const leases = @import("lease.zig");
const addresses = @import("../net/utp/address.zig");

pub const attempts_max = 9;
pub const packets_max = 256;
pub const Config = struct {
    gateway: Io.net.IpAddress,
    local_address: Io.net.IpAddress = .{ .ip4 = .{ .bytes = @splat(0), .port = 0 } },
};
pub const Options = struct {
    attempts: u8 = attempts_max,
    finish_boot_ms: ?i64 = null,
};
pub const Traffic = struct {
    requests_sent: u64 = 0,
    packets_received: u64 = 0,
    packets_ignored: u64 = 0,
};
pub const Exchange = struct { response: wire.Response, window: leases.Window };

pub const Client = struct {
    mutex: Io.Mutex = .init,
    socket: Io.net.Socket,
    gateway: Io.net.IpAddress,
    traffic: Traffic = .{},

    pub fn init(io: Io, config: Config) !Client {
        if (config.gateway != .ip4 or config.local_address != .ip4)
            return error.AddressFamilyUnsupported;
        try addresses.validate_peer(config.gateway);
        try addresses.validate_listen(config.local_address);
        return .{
            .socket = try config.local_address.bind(io, .{ .mode = .dgram, .protocol = .udp }),
            .gateway = config.gateway,
        };
    }

    pub fn deinit(self: *Client, io: Io) void {
        self.socket.close(io);
        self.* = undefined;
    }

    pub fn exchange(self: *Client, io: Io, request: wire.Request, options: Options) !Exchange {
        if (options.attempts == 0 or options.attempts > attempts_max)
            return error.NatPmpInvalidAttempts;
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        var outgoing: [12]u8 = undefined;
        const encoded = try wire.encode(request, &outgoing);
        const sent_boot_ms = Io.Clock.boot.now(io).toMilliseconds();
        var packets: u16 = 0;
        for (0..options.attempts) |attempt| {
            const timeout = try attempt_timeout(io, @intCast(attempt), options.finish_boot_ms);
            try self.socket.sendTimeout(io, &self.gateway, encoded, timeout);
            self.traffic.requests_sent +|= 1;
            if (try self.receive(io, request, timeout, &packets)) |response| return .{
                .response = response,
                .window = .{
                    .sent_boot_ms = sent_boot_ms,
                    .received_boot_ms = Io.Clock.boot.now(io).toMilliseconds(),
                },
            };
        }
        return error.NatPmpNoResponse;
    }

    fn receive(
        self: *Client,
        io: Io,
        request: wire.Request,
        timeout: Io.Timeout,
        packets: *u16,
    ) !?wire.Response {
        var bytes: [wire.packet_bytes_max + 1]u8 = undefined;
        while (Io.Clock.boot.now(io).nanoseconds < timeout.deadline.raw.nanoseconds) {
            const packet = self.socket.receiveTimeout(io, &bytes, timeout) catch |err|
                switch (err) {
                    error.Timeout => return null,
                    else => return err,
                };
            self.traffic.packets_received +|= 1;
            packets.* += 1;
            if (packets.* > packets_max) return error.NatPmpTooManyPackets;
            if (!packet.from.eql(&self.gateway) or packet.flags.trunc) {
                self.traffic.packets_ignored +|= 1;
                continue;
            }
            const response = wire.decode(packet.data, request) catch {
                self.traffic.packets_ignored +|= 1;
                continue;
            };
            return response;
        }
        return null;
    }
};

pub fn retry_delay_ms(attempt: u8) !u32 {
    if (attempt >= attempts_max) return error.NatPmpInvalidAttempts;
    return @as(u32, 250) << @as(u5, @intCast(attempt));
}

fn attempt_timeout(io: Io, attempt: u8, finish_boot_ms: ?i64) !Io.Timeout {
    const duration_ns = @as(i96, try retry_delay_ms(attempt)) * std.time.ns_per_ms;
    const now_ns = Io.Clock.boot.now(io).nanoseconds;
    var finish_ns = try std.math.add(i96, now_ns, duration_ns);
    if (finish_boot_ms) |limit_ms| {
        finish_ns = @min(finish_ns, @as(i96, limit_ms) * std.time.ns_per_ms);
        if (finish_ns <= now_ns) return error.NatPmpNoResponse;
    }
    return .{ .deadline = .{ .clock = .boot, .raw = .{ .nanoseconds = finish_ns } } };
}

const Gateway = struct {
    socket: Io.net.Socket,
    rogue: Io.net.Socket,
    drop_first: bool = false,
    noise: bool = false,
    forgery_only: bool = false,
    flood: bool = false,
    refusal: bool = false,
    requests: u8 = 0,
    source_ports: [2]u16 = @splat(0),

    fn init(io: Io) !Gateway {
        const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        const socket = try address.bind(io, .{ .mode = .dgram, .protocol = .udp });
        errdefer socket.close(io);
        return .{
            .socket = socket,
            .rogue = try address.bind(io, .{ .mode = .dgram, .protocol = .udp }),
        };
    }

    fn deinit(self: *Gateway, io: Io) void {
        self.socket.close(io);
        self.rogue.close(io);
    }

    fn run(self: *Gateway, io: Io) !void {
        const timeout: Io.Timeout = .{ .duration = .{
            .clock = .boot,
            .raw = .fromSeconds(3),
        } };
        var bytes: [64]u8 = undefined;
        const limit: usize = if (self.drop_first) 2 else 1;
        for (0..limit) |index| {
            const packet = try self.socket.receiveTimeout(io, &bytes, timeout);
            self.requests += 1;
            self.source_ports[index] = packet.from.getPort();
            try std.testing.expectEqualSlices(u8, &.{
                0, 2, 0, 0, 0x1a, 0xe1, 0x1a, 0xe1, 0, 0, 0x1c, 0x20,
            }, packet.data);
            if (self.drop_first and index == 0) continue;
            if (self.flood) {
                for (0..packets_max + 1) |sent| {
                    try self.socket.sendTimeout(io, &packet.from, &.{ 0, 130, 0 }, timeout);
                    if (sent % 32 == 31) try io.sleep(.fromMilliseconds(1), .awake);
                }
                continue;
            }
            var response = [_]u8{ 0, 130, 0, 0, 0, 0, 0, 7, 0x1a, 0xe1, 0x45, 0x67, 0, 0, 0, 2 };
            if (self.refusal) response[3] = 2;
            if (self.forgery_only) {
                try self.rogue.sendTimeout(io, &packet.from, &response, timeout);
                continue;
            }
            if (self.noise) {
                try self.rogue.sendTimeout(io, &packet.from, &response, timeout);
                response[9] ^= 1;
                try self.socket.sendTimeout(io, &packet.from, &response, timeout);
                response[9] ^= 1;
                try self.socket.sendTimeout(io, &packet.from, &.{ 0, 130, 0 }, timeout);
            }
            try self.socket.sendTimeout(io, &packet.from, &response, timeout);
        }
    }
};

fn request_mapping(client: *Client, io: Io, options: Options) !wire.Response {
    const result = try client.exchange(io, .{ .mapping = .{
        .protocol = .tcp,
        .internal_port = 6881,
        .external_port = 6881,
    } }, options);
    try std.testing.expect(result.window.received_boot_ms >= result.window.sent_boot_ms);
    return result.response;
}

const SuspendedClock = struct {
    fn now(userdata: ?*anyopaque, clock: Io.Clock) Io.Timestamp {
        if (clock == .awake) return .{ .nanoseconds = 0 };
        return testing_io.vtable.now(userdata, clock);
    }
};

test "NAT-PMP client: lease timing includes system suspension" {
    const io = testing_io;
    var gateway = try Gateway.init(io);
    defer gateway.deinit(io);
    var future = try io.concurrent(Gateway.run, .{ &gateway, io });
    defer future.cancel(io) catch {};
    var client = try Client.init(io, .{ .gateway = gateway.socket.address });
    defer client.deinit(io);
    var vtable = io.vtable.*;
    vtable.now = SuspendedClock.now;
    const suspended: Io = .{ .userdata = io.userdata, .vtable = &vtable };
    const before = Io.Clock.boot.now(io).toMilliseconds();
    const result = try client.exchange(suspended, .{ .mapping = .{
        .protocol = .tcp,
        .internal_port = 6881,
        .external_port = 6881,
    } }, .{ .attempts = 1 });
    try future.await(io);
    const lease = try leases.Lease.init(.{
        .protocol = .tcp,
        .internal_port = 6881,
        .external_port = 6881,
    }, result.response.mapping, result.window);
    try std.testing.expect(result.window.sent_boot_ms >= before);
    try std.testing.expect(result.window.received_boot_ms >= result.window.sent_boot_ms);
    try std.testing.expect(lease.valid(result.window.received_boot_ms));
}

test "NAT-PMP client: retry intervals are finite and match the nine standard attempts" {
    var total_ms: u32 = 0;
    for ([_]u32{ 250, 500, 1000, 2000, 4000, 8000, 16000, 32000, 64000 }, 0..) |value, index| {
        try std.testing.expectEqual(value, try retry_delay_ms(@intCast(index)));
        total_ms += value;
    }
    try std.testing.expectEqual(@as(u32, 127750), total_ms);
    try std.testing.expectError(error.NatPmpInvalidAttempts, retry_delay_ms(9));
    try std.testing.expectError(error.NatPmpInvalidAttempts, retry_delay_ms(255));
}

test "NAT-PMP client: real UDP retries retain their socket and discard unrelated replies" {
    const io = testing_io;
    var gateway = try Gateway.init(io);
    defer gateway.deinit(io);
    gateway.drop_first = true;
    gateway.noise = true;
    var future = try io.concurrent(Gateway.run, .{ &gateway, io });
    defer future.cancel(io) catch {};
    var client = try Client.init(io, .{ .gateway = gateway.socket.address });
    defer client.deinit(io);
    const response = try request_mapping(&client, io, .{ .attempts = 2 });
    try future.await(io);
    try std.testing.expectEqual(@as(u16, 0x4567), response.mapping.external_port);
    try std.testing.expectEqual(@as(u64, 2), client.traffic.requests_sent);
    try std.testing.expect(client.traffic.packets_ignored >= 2);
    try std.testing.expectEqual(@as(u8, 2), gateway.requests);
    try std.testing.expectEqual(gateway.source_ports[0], gateway.source_ports[1]);
}

test "NAT-PMP client: router refusal is a terminal response without a direct fallback" {
    const io = testing_io;
    var gateway = try Gateway.init(io);
    defer gateway.deinit(io);
    gateway.refusal = true;
    var future = try io.concurrent(Gateway.run, .{ &gateway, io });
    defer future.cancel(io) catch {};
    var client = try Client.init(io, .{ .gateway = gateway.socket.address });
    defer client.deinit(io);
    const response = try request_mapping(&client, io, .{});
    try future.await(io);
    try std.testing.expectEqual(@as(u16, 2), response.failure.result_code);
    try std.testing.expectEqual(@as(u64, 1), client.traffic.requests_sent);
}

test "NAT-PMP client: a valid response from another source port cannot create a lease" {
    const io = testing_io;
    var gateway = try Gateway.init(io);
    defer gateway.deinit(io);
    gateway.forgery_only = true;
    var future = try io.concurrent(Gateway.run, .{ &gateway, io });
    defer future.cancel(io) catch {};
    var client = try Client.init(io, .{ .gateway = gateway.socket.address });
    defer client.deinit(io);
    try std.testing.expectError(error.NatPmpNoResponse, request_mapping(&client, io, .{
        .attempts = 1,
    }));
    try future.await(io);
    try std.testing.expectEqual(@as(u64, 1), client.traffic.packets_ignored);
}

test "NAT-PMP client: cancellation joins a pending request and releases admission" {
    const io = testing_io;
    var gateway = try Gateway.init(io);
    defer gateway.deinit(io);
    var client = try Client.init(io, .{ .gateway = gateway.socket.address });
    defer client.deinit(io);
    var future = try io.concurrent(request_mapping, .{ &client, io, Options{} });
    defer _ = future.cancel(io) catch {};
    var bytes: [12]u8 = undefined;
    _ = try gateway.socket.receiveTimeout(io, &bytes, .{ .duration = .{
        .clock = .boot,
        .raw = .fromSeconds(2),
    } });
    try std.testing.expectError(error.Canceled, future.cancel(io));
    try std.testing.expectError(error.NatPmpNoResponse, request_mapping(&client, io, .{
        .attempts = 1,
    }));
    const requests_sent = client.traffic.requests_sent;
    try std.testing.expect(requests_sent == 1 or requests_sent == 2);
}

test "NAT-PMP client: malformed UDP flooding exhausts its packet budget" {
    const io = testing_io;
    var gateway = try Gateway.init(io);
    defer gateway.deinit(io);
    gateway.flood = true;
    var future = try io.concurrent(Gateway.run, .{ &gateway, io });
    defer future.cancel(io) catch {};
    var client = try Client.init(io, .{ .gateway = gateway.socket.address });
    defer client.deinit(io);
    try std.testing.expectError(error.NatPmpTooManyPackets, request_mapping(&client, io, .{
        .attempts = 3,
    }));
    try future.await(io);
    try std.testing.expectEqual(@as(u64, packets_max + 1), client.traffic.packets_received);
}

test "NAT-PMP client: silence and invalid admission have bounded failure without sends" {
    const io = testing_io;
    var gateway = try Gateway.init(io);
    defer gateway.deinit(io);
    var client = try Client.init(io, .{ .gateway = gateway.socket.address });
    defer client.deinit(io);
    try std.testing.expectError(error.NatPmpInvalidAttempts, request_mapping(&client, io, .{
        .attempts = 0,
    }));
    try std.testing.expectEqual(@as(u64, 0), client.traffic.requests_sent);
    try std.testing.expectError(error.NatPmpNoResponse, request_mapping(&client, io, .{
        .attempts = 1,
    }));
    try std.testing.expectEqual(@as(u64, 1), client.traffic.requests_sent);
    try std.testing.expectError(error.AddressFamilyUnsupported, Client.init(io, .{
        .gateway = .{ .ip6 = .loopback(wire.gateway_port) },
    }));
}
