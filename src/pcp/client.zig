const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const wire = @import("message.zig");

pub const attempts_max = 4;
pub const Config = struct { gateway: Io.net.IpAddress, local_address: Io.net.IpAddress };
pub const Exchange = struct { response: wire.Response, sent_boot_ms: i64 };
pub const Client = struct {
    socket: Io.net.Socket,
    gateway: Io.net.IpAddress,

    pub fn init(io: Io, config: Config) !Client {
        if (config.gateway.getPort() == 0) return error.InvalidGateway;
        try validate_address(config.gateway);
        try validate_address(config.local_address);
        if (std.meta.activeTag(config.gateway) != std.meta.activeTag(config.local_address))
            return error.AddressFamilyMismatch;
        return .{
            .socket = try config.local_address.bind(io, .{ .mode = .dgram, .protocol = .udp }),
            .gateway = config.gateway,
        };
    }

    pub fn deinit(self: *Client, io: Io) void {
        self.socket.close(io);
        self.* = undefined;
    }

    pub fn exchange(self: *Client, io: Io, request: wire.Request) !Exchange {
        return self.exchange_attempts(io, request, attempts_max);
    }

    pub fn exchange_attempts(
        self: *Client,
        io: Io,
        request: wire.Request,
        attempts: u8,
    ) !Exchange {
        return self.exchange_before(io, request, attempts, std.math.maxInt(i64));
    }

    pub fn exchange_before(
        self: *Client,
        io: Io,
        request: wire.Request,
        attempts: u8,
        finish_boot_ms: i64,
    ) !Exchange {
        if (attempts == 0 or attempts > attempts_max) return error.InvalidAttempts;
        var bytes: [60]u8 = undefined;
        const encoded = try wire.encode(request, &bytes);
        const sent_boot_ms = Io.Clock.boot.now(io).toMilliseconds();
        var packets: u16 = 0;
        for (0..attempts) |attempt| {
            const delay_ms: i64 = @as(i64, 3000) << @as(u6, @intCast(attempt));
            const now_ns = Io.Clock.boot.now(io).nanoseconds;
            const limit_ns = @as(i96, finish_boot_ms) * std.time.ns_per_ms;
            const finish = @min(limit_ns, now_ns + delay_ms * std.time.ns_per_ms);
            if (finish <= now_ns) return error.NoResponse;
            const timeout: Io.Timeout = .{ .deadline = .{
                .clock = .boot,
                .raw = .{ .nanoseconds = finish },
            } };
            try self.socket.sendTimeout(io, &self.gateway, encoded, timeout);
            if (try self.receive(io, request, timeout, &packets)) |response|
                return .{ .response = response, .sent_boot_ms = sent_boot_ms };
        }
        return error.NoResponse;
    }

    fn receive(
        self: *Client,
        io: Io,
        request: wire.Request,
        timeout: Io.Timeout,
        packets: *u16,
    ) !?wire.Response {
        var bytes: [1101]u8 = undefined;
        while (Io.Clock.boot.now(io).nanoseconds < timeout.deadline.raw.nanoseconds) {
            const packet = self.socket.receiveTimeout(io, &bytes, timeout) catch |err|
                switch (err) {
                    error.Timeout => return null,
                    else => return err,
                };
            packets.* += 1;
            if (packets.* > 256) return error.PacketBudgetExhausted;
            if (packet.flags.trunc or !packet.from.eql(&self.gateway)) continue;
            return wire.decode(packet.data, request) catch |err| switch (err) {
                error.PcpVersionUnsupported => return err,
                else => continue,
            };
        }
        return null;
    }
};

const FakeGateway = struct {
    socket: Io.net.Socket,

    fn run(self: *FakeGateway, io: Io) !void {
        var bytes: [128]u8 = undefined;
        const timeout: Io.Timeout = .{ .duration = .{
            .clock = .boot,
            .raw = .fromSeconds(2),
        } };
        const packet = try self.socket.receiveTimeout(io, &bytes, timeout);
        try std.testing.expectEqual(@as(usize, 60), packet.data.len);
        try std.testing.expectEqualSlices(u8, &.{ 2, 1, 0, 0, 0, 0, 0, 120 }, bytes[0..8]);
        try std.testing.expectEqualSlices(u8, &.{ 17, 0, 0, 0, 0x1a, 0xe1 }, bytes[36..42]);
        var response: [60]u8 = @splat(0);
        response[0] = 2;
        response[1] = 129;
        response[7] = 120;
        response[11] = 9;
        @memcpy(response[24..36], bytes[24..36]);
        response[36] = 17;
        response[40] = 0x1a;
        response[41] = 0xe1;
        response[42] = 0x23;
        response[43] = 0x45;
        response[54] = 255;
        response[55] = 255;
        @memcpy(response[56..60], &[4]u8{ 203, 0, 113, 7 });
        var forged = response;
        forged[24] ^= 1;
        try self.socket.sendTimeout(io, &packet.from, &forged, timeout);
        try self.socket.sendTimeout(io, &packet.from, &response, timeout);
    }
};

test "independent loopback PCP gateway grants MAP after rejecting forged nonce" {
    const io = testing_io;
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var gateway: FakeGateway = .{
        .socket = try local.bind(io, .{ .mode = .dgram, .protocol = .udp }),
    };
    defer gateway.socket.close(io);
    var future = try io.concurrent(FakeGateway.run, .{ &gateway, io });
    defer future.cancel(io) catch {};
    var client = try Client.init(io, .{
        .gateway = gateway.socket.address,
        .local_address = local,
    });
    defer client.deinit(io);
    const result = try client.exchange(io, .{
        .client_address = .{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 255, 255, 127, 0, 0, 1 },
        .nonce = @splat(7),
        .protocol = .udp,
        .internal_port = 6881,
        .lifetime_seconds = 120,
    });
    try future.await(io);
    try std.testing.expectEqual(@as(u16, 0x2345), result.response.external_port);
    try std.testing.expectEqual(@as(u32, 120), result.response.lifetime_seconds);
    try std.testing.expect(result.sent_boot_ms <= Io.Clock.boot.now(io).toMilliseconds());
}

fn validate_address(address: Io.net.IpAddress) !void {
    switch (address) {
        .ip4 => |ip| {
            if (ip.bytes[0] == 0 or ip.bytes[0] >= 224)
                return error.InvalidAddress;
        },
        .ip6 => |ip| {
            if (std.mem.allEqual(u8, &ip.bytes, 0) or ip.bytes[0] == 255)
                return error.InvalidAddress;
        },
    }
}
