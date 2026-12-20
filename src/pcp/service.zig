const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const wire = @import("message.zig");
const leases = @import("lease.zig");
const transport = @import("client.zig");

pub const stop_budget_ms = 500;

pub const Config = struct {
    gateway: Io.net.IpAddress,
    local_address: Io.net.IpAddress,
    client_address: [16]u8,
    tcp_port: u16 = 0,
    udp_port: u16 = 0,
    lifetime_seconds: u32 = 3600,
    attempts: u8 = transport.attempts_max,
};
pub const Mapping = struct {
    protocol: wire.Protocol,
    internal_port: u16,
    external_port: u16,
    external_address: [16]u8,
    nonce: [12]u8,
    obtained_at_boot_ms: i64,
    expires_at_boot_ms: i64,
};
pub const Snapshot = struct {
    provider: enum { pcp } = .pcp,
    phase: enum { stopped, mapping, mapped, failed } = .stopped,
    mappings: [2]?Mapping = @splat(null),
    generation: u64 = 0,
    protocols: [2]wire.Protocol = .{ .udp, .tcp },
    internal_ports: [2]u16 = @splat(0),
    gateway: ?Io.net.IpAddress = null,
    local_address: ?Io.net.IpAddress = null,
    client_address: [16]u8 = @splat(0),
    expired: [2]bool = @splat(false),
    revoked: bool = false,
    failure: ?anyerror = null,
    cleanup_failure: ?anyerror = null,
    gateway_result: ?u8 = null,
};

pub const Service = struct {
    lifecycle_mutex: Io.Mutex = .init,
    mutex: Io.Mutex = .init,
    client: ?transport.Client = null,
    config: ?Config = null,
    future: ?Io.Future(void) = null,
    status: Snapshot = .{},
    requests: [2]wire.Request = undefined,
    attempted: [2]bool = @splat(false),
    responded: [2]bool = @splat(false),
    owned_leases: [2]?leases.Lease = @splat(null),
    epoch: leases.Epoch = .{},

    pub fn start(self: *Service, io: Io, config: Config) !Snapshot {
        try self.lifecycle_mutex.lock(io);
        defer self.lifecycle_mutex.unlock(io);
        if (self.client != null) return error.AlreadyRunning;
        if ((config.tcp_port == 0 and config.udp_port == 0) or config.lifetime_seconds == 0)
            return error.InvalidConfig;
        if (config.attempts == 0 or config.attempts > transport.attempts_max)
            return error.InvalidConfig;
        const encoded_address = address_bytes(config.local_address);
        if (!std.mem.eql(u8, &encoded_address, &config.client_address))
            return error.ClientAddressMismatch;
        self.client = try transport.Client.init(io, .{
            .gateway = config.gateway,
            .local_address = config.local_address,
        });
        errdefer {
            self.client.?.deinit(io);
            self.client = null;
        }
        self.config = config;
        errdefer self.config = null;
        self.epoch = .{};
        self.attempted = @splat(false);
        self.responded = @splat(false);
        self.mutex.lockUncancelable(io);
        self.status = .{
            .phase = .mapping,
            .generation = self.status.generation +| 1,
            .gateway = config.gateway,
            .local_address = config.local_address,
            .client_address = config.client_address,
            .internal_ports = .{ config.udp_port, config.tcp_port },
        };
        self.owned_leases = @splat(null);
        self.mutex.unlock(io);
        for (&self.requests, 0..) |*request, index| {
            var nonce: [12]u8 = undefined;
            io.random(&nonce);
            if (std.mem.allEqual(u8, &nonce, 0)) return error.InvalidEntropy;
            request.* = .{
                .client_address = config.client_address,
                .nonce = nonce,
                .protocol = if (index == 0) .udp else .tcp,
                .internal_port = if (index == 0) config.udp_port else config.tcp_port,
                .lifetime_seconds = config.lifetime_seconds,
            };
        }
        self.future = try io.concurrent(run, .{ self, io });
        return self.snapshot(io);
    }

    pub fn snapshot(self: *Service, io: Io) Snapshot {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        var result = self.status;
        const now = Io.Clock.boot.now(io).toMilliseconds();
        for (self.owned_leases, 0..) |optional, index| {
            const lease = optional orelse continue;
            if (!lease.valid(now)) {
                result.phase = .mapping;
                result.expired[index] = true;
                continue;
            }
            result.mappings[index] = .{
                .protocol = lease.request.protocol,
                .internal_port = lease.request.internal_port,
                .external_port = lease.response.external_port,
                .external_address = lease.response.external_address,
                .nonce = lease.request.nonce,
                .obtained_at_boot_ms = lease.obtained_boot_ms,
                .expires_at_boot_ms = lease.expires_boot_ms,
            };
        }
        return result;
    }

    pub fn stop(self: *Service, io: Io) !Snapshot {
        const now_ms = Io.Clock.boot.now(io).toMilliseconds();
        return self.stop_before(io, now_ms + stop_budget_ms);
    }

    pub fn stop_before(self: *Service, io: Io, finish_boot_ms: i64) !Snapshot {
        try self.lifecycle_mutex.lock(io);
        defer self.lifecycle_mutex.unlock(io);
        if (self.future) |*future| future.cancel(io);
        self.future = null;
        self.mutex.lockUncancelable(io);
        self.owned_leases = @splat(null);
        self.status.phase = .stopped;
        self.status.revoked = true;
        self.status.generation +|= 1;
        self.mutex.unlock(io);
        for (self.attempted, self.responded, 0..) |attempted, responded, index| {
            if (!attempted or !responded) continue;
            self.delete_one(io, index, finish_boot_ms) catch |err| {
                self.mutex.lockUncancelable(io);
                self.status.cleanup_failure = err;
                self.mutex.unlock(io);
                if (err == error.Canceled) break;
            };
        }
        if (self.client) |*client| client.deinit(io);
        self.client = null;
        self.config = null;
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.owned_leases = @splat(null);
        self.status.phase = .stopped;
        return self.status;
    }

    fn delete_one(self: *Service, io: Io, index: usize, finish_boot_ms: i64) !void {
        var request = self.requests[index];
        request.lifetime_seconds = 0;
        const result = try self.client.?.exchange_before(io, request, 1, finish_boot_ms);
        if (result.response.result_code != 0) return error.DeletionRefused;
        self.attempted[index] = false;
    }

    fn run(self: *Service, io: Io) void {
        self.work(io) catch |err| {
            if (err == error.Canceled) return;
            self.mutex.lockUncancelable(io);
            defer self.mutex.unlock(io);
            self.status.phase = .failed;
            self.status.failure = err;
            self.owned_leases = @splat(null);
        };
    }

    fn work(self: *Service, io: Io) !void {
        while (true) {
            var next_ms = Io.Clock.boot.now(io).toMilliseconds() + 60000;
            for (self.requests, 0..) |request, index| {
                if (request.internal_port == 0) continue;
                self.mutex.lockUncancelable(io);
                const lease = self.owned_leases[index];
                self.mutex.unlock(io);
                const now = Io.Clock.boot.now(io).toMilliseconds();
                if (lease == null or now >= lease.?.renew_boot_ms) {
                    self.map(io, index) catch |err| {
                        if (err == error.Canceled) return err;
                        self.invalidate(io, err);
                        try io.sleep(.fromSeconds(4), .boot);
                        next_ms = Io.Clock.boot.now(io).toMilliseconds();
                        break;
                    };
                }
                self.mutex.lockUncancelable(io);
                if (self.owned_leases[index]) |current|
                    next_ms = @min(next_ms, current.renew_boot_ms);
                self.mutex.unlock(io);
            }
            const now = Io.Clock.boot.now(io).toMilliseconds();
            try io.sleep(.fromMilliseconds(@max(1, next_ms - now)), .boot);
        }
    }

    fn invalidate(self: *Service, io: Io, failure: anyerror) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.owned_leases = @splat(null);
        self.status.phase = .mapping;
        self.status.failure = failure;
        self.status.generation +|= 1;
    }

    fn map(self: *Service, io: Io, index: usize) !void {
        self.attempted[index] = true;
        const attempts = self.config.?.attempts;
        const result = try self.client.?.exchange_attempts(io, self.requests[index], attempts);
        self.responded[index] = true;
        const now = Io.Clock.boot.now(io).toMilliseconds();
        const reboot = try self.epoch.observe(result.response.epoch_seconds, now);
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const previous = self.owned_leases[index];
        const address_changed = if (previous) |lease|
            !std.mem.eql(u8, &lease.response.external_address, &result.response.external_address)
        else
            false;
        if (reboot or address_changed) {
            self.owned_leases = @splat(null);
            self.status.generation +|= 1;
        }
        if (result.response.result_code != 0) {
            self.status.gateway_result = result.response.result_code;
            return error.GatewayRefused;
        }
        self.owned_leases[index] = try leases.Lease.init(
            self.requests[index],
            result.response,
            result.sent_boot_ms,
        );
        self.requests[index].external_port = result.response.external_port;
        self.requests[index].external_address = result.response.external_address;
        self.status.failure = null;
        self.status.phase = .mapped;
        for (self.requests, self.owned_leases) |request, lease| {
            if (request.internal_port != 0 and lease == null) self.status.phase = .mapping;
        }
    }
};

test "snapshot expiry withdraws endpoint without waiting for worker renewal" {
    const io = testing_io;
    var service: Service = .{};
    const request: wire.Request = .{
        .client_address = @splat(0),
        .nonce = @splat(1),
        .protocol = .udp,
        .internal_port = 6881,
    };
    const response: wire.Response = .{
        .result_code = 0,
        .lifetime_seconds = 1,
        .epoch_seconds = 0,
        .external_port = 6881,
        .external_address = @splat(1),
    };
    service.status.phase = .mapped;
    const sent_boot_ms = Io.Clock.boot.now(io).toMilliseconds() - 2000;
    service.owned_leases[0] = try leases.Lease.init(request, response, sent_boot_ms);
    const snapshot = service.snapshot(io);
    try std.testing.expect(snapshot.mappings[0] == null);
    try std.testing.expect(snapshot.expired[0]);
    try std.testing.expect(snapshot.phase == .mapping);
}

fn address_bytes(address: Io.net.IpAddress) [16]u8 {
    return switch (address) {
        .ip4 => |ip| mapped: {
            var bytes: [16]u8 = @splat(0);
            bytes[10] = 255;
            bytes[11] = 255;
            @memcpy(bytes[12..16], &ip.bytes);
            break :mapped bytes;
        },
        .ip6 => |ip| ip.bytes,
    };
}
