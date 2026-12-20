const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const module = @import("service.zig");

pub const Gateway = struct {
    socket: Io.net.Socket,
    mappings: [2]std.atomic.Value(u32) = @splat(.init(0)),
    deletions: [2]std.atomic.Value(u32) = @splat(.init(0)),
    suggested: [2]std.atomic.Value(u16) = @splat(.init(0)),
    epoch_offset_seconds: std.atomic.Value(i64),
    refuse_tcp: bool = false,
    deletion_result: u16 = 0,
    silent: std.atomic.Value(bool) = .init(false),
    observe_service: ?*module.Service = null,
    advertised_during_cleanup: std.atomic.Value(u32) = .init(0),

    pub fn init(io: Io) !Gateway {
        const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        return .{
            .socket = try address.bind(io, .{ .mode = .dgram, .protocol = .udp }),
            .epoch_offset_seconds = .init(100 - @divTrunc(
                Io.Clock.boot.now(io).toMilliseconds(),
                1000,
            )),
        };
    }

    pub fn run(self: *Gateway, io: Io) !void {
        var bytes: [32]u8 = undefined;
        while (true) {
            const packet = try self.socket.receive(io, &bytes);
            if (self.silent.load(.acquire)) continue;
            try std.testing.expect(!packet.flags.trunc);
            try std.testing.expect(packet.data.len == 2 or packet.data.len == 12);
            try std.testing.expectEqual(@as(u8, 0), packet.data[0]);
            var response: [16]u8 = @splat(0);
            response[1] = 128 + packet.data[1];
            const epoch = @divTrunc(Io.Clock.boot.now(io).toMilliseconds(), 1000) +
                self.epoch_offset_seconds.load(.acquire);
            std.mem.writeInt(u32, response[4..8], @intCast(epoch), .big);
            if (packet.data[1] == 0) {
                try std.testing.expectEqual(@as(usize, 2), packet.data.len);
                @memcpy(response[8..12], &@as([4]u8, .{ 203, 0, 113, 9 }));
                try self.socket.send(io, &packet.from, response[0..12]);
                continue;
            }
            try self.mapping_response(io, packet.data, &response);
            try self.socket.send(io, &packet.from, &response);
        }
    }

    fn mapping_response(self: *Gateway, io: Io, request: []const u8, response: *[16]u8) !void {
        try std.testing.expectEqual(@as(usize, 12), request.len);
        try std.testing.expect(request[1] == 1 or request[1] == 2);
        try std.testing.expectEqualSlices(u8, &.{ 0, 0 }, request[2..4]);
        const index = request[1] - 1;
        const port = std.mem.readInt(u16, request[4..6], .big);
        try std.testing.expectEqual(6881 + @as(u16, index), port);
        std.mem.writeInt(u16, response[8..10], port, .big);
        if (std.mem.readInt(u32, request[8..12], .big) == 0) {
            try std.testing.expectEqualSlices(u8, &.{ 0, 0 }, request[6..8]);
            if (self.observe_service) |service| {
                const published = service.snapshot(io);
                if (published.external_address != null or
                    published.mappings[0] != null or published.mappings[1] != null)
                {
                    _ = self.advertised_during_cleanup.fetchAdd(1, .acq_rel);
                }
            }
            _ = self.deletions[index].fetchAdd(1, .acq_rel);
            std.mem.writeInt(u16, response[2..4], self.deletion_result, .big);
            return;
        }
        _ = self.mappings[index].fetchAdd(1, .acq_rel);
        self.suggested[index].store(std.mem.readInt(u16, request[6..8], .big), .release);
        if (self.refuse_tcp and index == 1) {
            response[3] = 2;
            return;
        }
        std.mem.writeInt(u16, response[10..12], port + 10000, .big);
        std.mem.writeInt(u32, response[12..16], 2, .big);
    }

    pub fn config(self: *Gateway) module.Config {
        return .{ .gateway = self.socket.address, .udp_port = 6881, .tcp_port = 6882 };
    }

    fn restart(self: *Gateway, io: Io) void {
        self.epoch_offset_seconds.store(-@divTrunc(
            Io.Clock.boot.now(io).toMilliseconds(),
            1000,
        ), .release);
    }
};

test "NAT-PMP service: stop withdraws both mappings before gateway cleanup" {
    const io = testing_io;
    var service: module.Service = .{};
    var gateway = try Gateway.init(io);
    defer gateway.socket.close(io);
    gateway.observe_service = &service;
    var remote = try io.concurrent(Gateway.run, .{ &gateway, io });
    defer remote.cancel(io) catch {};
    defer _ = service.stop(io) catch {};
    _ = try service.start(io, gateway.config());
    _ = try wait_mapped(&service, io, 0);
    const stopped = try service.stop(io);
    try std.testing.expectEqual(module.Phase.stopped, stopped.phase);
    for (&gateway.deletions) |*count| {
        try std.testing.expectEqual(@as(u32, 1), count.load(.acquire));
    }
    try std.testing.expectEqual(@as(u32, 0), gateway.advertised_during_cleanup.load(.acquire));
}

fn wait_mapped(service: *module.Service, io: Io, restarts: u64) !module.Snapshot {
    const end = Io.Clock.boot.now(io).toMilliseconds() + 12000;
    while (Io.Clock.boot.now(io).toMilliseconds() < end) {
        const value = service.snapshot(io);
        if (value.failure) |failure| return failure;
        if (value.phase == .mapped and value.restarts >= restarts) return value;
        try io.sleep(.fromMilliseconds(5), .boot);
    }
    return error.Timeout;
}

test "NAT-PMP service: two protocols renew assigned ports and stop deletes only owned requests" {
    const io = testing_io;
    var gateway = try Gateway.init(io);
    defer gateway.socket.close(io);
    var remote = try io.concurrent(Gateway.run, .{ &gateway, io });
    defer remote.cancel(io) catch {};
    var service: module.Service = .{};
    defer _ = service.stop(io) catch {};
    _ = try service.start(io, gateway.config());
    const initial = try wait_mapped(&service, io, 0);
    try std.testing.expectEqualSlices(u8, &.{ 203, 0, 113, 9 }, &initial.external_address.?);
    try std.testing.expectEqual(@as(u16, 16881), initial.mappings[0].?.external_port);
    try std.testing.expectEqual(@as(u16, 16882), initial.mappings[1].?.external_port);
    const end = Io.Clock.boot.now(io).toMilliseconds() + 5000;
    while (gateway.mappings[0].load(.acquire) < 2 or gateway.mappings[1].load(.acquire) < 2) {
        if (Io.Clock.boot.now(io).toMilliseconds() >= end) return error.Timeout;
        try io.sleep(.fromMilliseconds(5), .boot);
    }
    _ = try wait_mapped(&service, io, 0);
    try std.testing.expectEqual(@as(u16, 16881), gateway.suggested[0].load(.acquire));
    try std.testing.expectEqual(@as(u16, 16882), gateway.suggested[1].load(.acquire));
    const stopped = try service.stop(io);
    try std.testing.expectEqual(module.Phase.stopped, stopped.phase);
    try std.testing.expectEqual(@as(?anyerror, null), stopped.cleanup_failure);
    for (0..2) |index| {
        try std.testing.expect(stopped.mappings[index] == null);
        try std.testing.expectEqual(@as(u32, 1), gateway.deletions[index].load(.acquire));
    }
    _ = try service.stop(io);
    _ = try service.start(io, gateway.config());
    _ = try wait_mapped(&service, io, 0);
}

test "NAT-PMP service: gateway restart invalidates leases and reacquires preferred ports" {
    const io = testing_io;
    var gateway = try Gateway.init(io);
    defer gateway.socket.close(io);
    var remote = try io.concurrent(Gateway.run, .{ &gateway, io });
    defer remote.cancel(io) catch {};
    var service: module.Service = .{};
    defer _ = service.stop(io) catch {};
    _ = try service.start(io, gateway.config());
    _ = try wait_mapped(&service, io, 0);
    gateway.restart(io);
    const recovered = try wait_mapped(&service, io, 1);
    try std.testing.expectEqual(@as(u64, 1), recovered.restarts);
    try std.testing.expectEqual(@as(u16, 16881), gateway.suggested[0].load(.acquire));
    try std.testing.expectEqual(@as(u16, 16882), gateway.suggested[1].load(.acquire));
}

test "NAT-PMP service: refusal preserves its code and removes a preceding successful mapping" {
    const io = testing_io;
    var gateway = try Gateway.init(io);
    defer gateway.socket.close(io);
    gateway.refuse_tcp = true;
    var remote = try io.concurrent(Gateway.run, .{ &gateway, io });
    defer remote.cancel(io) catch {};
    var service: module.Service = .{};
    defer _ = service.stop(io) catch {};
    _ = try service.start(io, gateway.config());
    const end = Io.Clock.boot.now(io).toMilliseconds() + 3000;
    while (service.snapshot(io).phase != .failed) {
        if (Io.Clock.boot.now(io).toMilliseconds() >= end) return error.Timeout;
        try io.sleep(.fromMilliseconds(5), .boot);
    }
    const failed = service.snapshot(io);
    try std.testing.expectEqual(@as(?anyerror, error.NatPmpGatewayRefused), failed.failure);
    try std.testing.expectEqual(@as(?u16, 2), failed.gateway_result);
    try std.testing.expect(failed.mappings[0] == null and failed.mappings[1] == null);
    const stopped = try service.stop(io);
    try std.testing.expectEqual(@as(?anyerror, error.NatPmpGatewayRefused), stopped.failure);
    try std.testing.expectEqual(@as(u32, 1), gateway.deletions[0].load(.acquire));
}

test "NAT-PMP service: worker admission failure closes startup state and leaves restart possible" {
    const io = testing_io;
    var gateway = try Gateway.init(io);
    defer gateway.socket.close(io);
    var service: module.Service = .{};
    defer _ = service.stop(io) catch {};
    var vtable = io.vtable.*;
    vtable.concurrent = Io.failing.vtable.concurrent;
    const exhausted: Io = .{ .userdata = io.userdata, .vtable = &vtable };
    try std.testing.expectError(
        error.ConcurrencyUnavailable,
        service.start(exhausted, gateway.config()),
    );
    try std.testing.expectEqual(module.Phase.failed, service.snapshot(io).phase);
    _ = try service.stop(io);
    var remote = try io.concurrent(Gateway.run, .{ &gateway, io });
    defer remote.cancel(io) catch {};
    _ = try service.start(io, gateway.config());
    _ = try wait_mapped(&service, io, 0);
}

test "NAT-PMP service: expired mappings disappear while an unresponsive gateway is pending" {
    const io = testing_io;
    var gateway = try Gateway.init(io);
    defer gateway.socket.close(io);
    var remote = try io.concurrent(Gateway.run, .{ &gateway, io });
    defer remote.cancel(io) catch {};
    var service: module.Service = .{};
    defer _ = service.stop(io) catch {};
    _ = try service.start(io, gateway.config());
    const mapped = try wait_mapped(&service, io, 0);
    gateway.silent.store(true, .release);
    const expires = @max(
        mapped.mappings[0].?.expires_at_boot_ms,
        mapped.mappings[1].?.expires_at_boot_ms,
    );
    const now = Io.Clock.boot.now(io).toMilliseconds();
    if (expires >= now) try io.sleep(.fromMilliseconds(expires - now + 1), .boot);
    const expired = service.snapshot(io);
    try std.testing.expectEqual(module.Phase.mapping, expired.phase);
    try std.testing.expect(expired.mappings[0] == null and expired.mappings[1] == null);
    const stopped = try service.stop(io);
    try std.testing.expectEqual(@as(?anyerror, null), stopped.failure);
    try std.testing.expectEqual(@as(?anyerror, error.NatPmpNoResponse), stopped.cleanup_failure);
}

test "NAT-PMP service: a warmed native pool joins mapping and cleanup without allocation denial" {
    const Runtime = @import("../io/runtime.zig").Runtime;
    const runtime = try std.testing.allocator.create(Runtime);
    defer std.testing.allocator.destroy(runtime);
    try runtime.init();
    defer runtime.deinit();
    const io = runtime.io();
    var gateway = try Gateway.init(testing_io);
    defer gateway.socket.close(testing_io);
    var remote = try testing_io.concurrent(Gateway.run, .{ &gateway, testing_io });
    defer remote.cancel(testing_io) catch {};
    const before = runtime.pool.snapshot();
    var service: module.Service = .{};
    defer _ = service.stop(io) catch {};
    _ = try service.start(io, gateway.config());
    _ = try wait_mapped(&service, io, 0);
    _ = try service.stop(io);
    try runtime.quiesce();
    const after = runtime.pool.snapshot();
    try std.testing.expectEqual(before.denied, after.denied);
    try std.testing.expectEqual(@as(u32, 0), after.used);
    try std.testing.expectEqual(after.calls - before.calls, after.releases - before.releases);
}

test "NAT-PMP service: invalid ports lifetimes and families fail before worker admission" {
    const io = testing_io;
    var service: module.Service = .{};
    defer _ = service.stop(io) catch {};
    var config: module.Config = .{ .gateway = .{ .ip4 = .loopback(5351) } };
    try std.testing.expectError(error.NatPmpInvalidLease, service.start(io, config));
    config.tcp_port = 6882;
    config.lifetime_seconds = 0;
    try std.testing.expectError(error.NatPmpInvalidLease, service.start(io, config));
    config.lifetime_seconds = 7200;
    config.gateway = .{ .ip6 = .loopback(5351) };
    try std.testing.expectError(error.AddressFamilyUnsupported, service.start(io, config));
    try std.testing.expect(service.future == null and service.client == null);
}

test "NAT-PMP service: cleanup refusal cannot replace the original gateway failure code" {
    const io = testing_io;
    var gateway = try Gateway.init(io);
    defer gateway.socket.close(io);
    gateway.refuse_tcp = true;
    gateway.deletion_result = 4;
    var remote = try io.concurrent(Gateway.run, .{ &gateway, io });
    defer remote.cancel(io) catch {};
    var service: module.Service = .{};
    defer _ = service.stop(io) catch {};
    _ = try service.start(io, gateway.config());
    const end = Io.Clock.boot.now(io).toMilliseconds() + 3000;
    while (service.snapshot(io).phase != .failed) {
        if (Io.Clock.boot.now(io).toMilliseconds() >= end) return error.Timeout;
        try io.sleep(.fromMilliseconds(5), .boot);
    }
    const stopped = try service.stop(io);
    try std.testing.expectEqual(@as(?u16, 2), stopped.gateway_result);
    try std.testing.expectEqual(@as(?u16, 4), stopped.cleanup_gateway_result);
    try std.testing.expectEqual(@as(?anyerror, error.NatPmpGatewayRefused), stopped.failure);
    const expected: ?anyerror = error.NatPmpGatewayRefused;
    try std.testing.expectEqual(expected, stopped.cleanup_failure);
}
