const std = @import("std");
const Io = std.Io;
const wire = @import("message.zig");
const client_module = @import("client.zig");
const leases = @import("lease.zig");

pub const stop_budget_ms = 500;

pub const Phase = enum { stopped, mapping, mapped, failed };
pub const Config = struct {
    gateway: Io.net.IpAddress,
    local_address: Io.net.IpAddress = .{ .ip4 = .{ .bytes = @splat(0), .port = 0 } },
    tcp_port: u16 = 0,
    udp_port: u16 = 0,
    lifetime_seconds: u32 = wire.lifetime_seconds_default,
    attempts: u8 = client_module.attempts_max,

    fn port(self: Config, index: usize) u16 {
        return if (index == 0) self.udp_port else self.tcp_port;
    }
};
pub const Mapping = struct {
    protocol: wire.Protocol,
    internal_port: u16,
    external_port: u16,
    expires_at_boot_ms: i64,
};
pub const Snapshot = struct {
    phase: Phase = .stopped,
    external_address: ?[4]u8 = null,
    mappings: [2]?Mapping = @splat(null),
    traffic: client_module.Traffic = .{},
    restarts: u64 = 0,
    failure: ?anyerror = null,
    gateway_result: ?u16 = null,
    cleanup_failure: ?anyerror = null,
    cleanup_gateway_result: ?u16 = null,
};
const State = struct {
    status: Snapshot = .{},
    leases: [2]?leases.Lease = @splat(null),
    attempted: [2]bool = @splat(false),
    preferred_ports: [2]u16 = @splat(0),
};

pub const Service = struct {
    lifecycle_mutex: Io.Mutex = .init,
    mutex: Io.Mutex = .init,
    client: ?client_module.Client = null,
    config: ?Config = null,
    future: ?Io.Future(void) = null,
    epoch: leases.Epoch = .{},
    recreate_at_boot_ms: i64 = 0,
    state: State = .{},

    pub fn start(self: *Service, io: Io, config: Config) !Snapshot {
        try self.lifecycle_mutex.lock(io);
        defer self.lifecycle_mutex.unlock(io);
        if (self.future != null or self.client != null) return error.NatPmpAlreadyRunning;
        if ((config.tcp_port == 0 and config.udp_port == 0) or config.lifetime_seconds == 0)
            return error.NatPmpInvalidLease;
        if (config.attempts == 0 or config.attempts > client_module.attempts_max)
            return error.NatPmpInvalidAttempts;
        self.client = try client_module.Client.init(io, .{
            .gateway = config.gateway,
            .local_address = config.local_address,
        });
        self.config = config;
        self.epoch = .{};
        self.recreate_at_boot_ms = 0;
        self.mutex.lockUncancelable(io);
        self.state = .{ .status = .{ .phase = .mapping } };
        self.mutex.unlock(io);
        self.future = io.concurrent(run, .{ self, io }) catch |err| {
            self.client.?.deinit(io);
            self.client = null;
            self.config = null;
            self.fail(io, err);
            return err;
        };
        return self.snapshot(io);
    }

    pub fn snapshot(self: *Service, io: Io) Snapshot {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        var result = self.state.status;
        if (result.phase == .stopped or result.phase == .failed) return result;
        const now = Io.Clock.boot.now(io).toMilliseconds();
        for (self.state.leases, 0..) |optional, index| {
            const lease = optional orelse continue;
            if (!lease.valid(now)) {
                result.phase = .mapping;
                continue;
            }
            result.mappings[index] = .{
                .protocol = lease.mapping.protocol,
                .internal_port = lease.mapping.internal_port,
                .external_port = lease.mapping.external_port,
                .expires_at_boot_ms = lease.expires_at_boot_ms,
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
        self.state.leases = @splat(null);
        self.state.status.phase = .stopped;
        self.state.status.external_address = null;
        self.mutex.unlock(io);
        self.delete_attempted(io, finish_boot_ms);
        if (self.client) |*client| client.deinit(io);
        self.client = null;
        self.config = null;
        self.mutex.lockUncancelable(io);
        self.state.attempted = @splat(false);
        self.state.preferred_ports = @splat(0);
        const result = self.state.status;
        self.mutex.unlock(io);
        return result;
    }

    fn run(self: *Service, io: Io) void {
        self.work(io) catch |err| {
            if (err == error.Canceled) return;
            self.fail(io, err);
            const now_ms = Io.Clock.boot.now(io).toMilliseconds();
            self.delete_attempted(io, now_ms + stop_budget_ms);
        };
    }

    fn work(self: *Service, io: Io) !void {
        while (true) {
            const now = Io.Clock.boot.now(io).toMilliseconds();
            if (self.recreate_at_boot_ms > now) {
                try io.sleep(.fromMilliseconds(self.recreate_at_boot_ms - now), .boot);
                continue;
            }
            if (self.next_renewal(io, now) <= now) {
                try self.refresh_address(io);
                if (self.recreate_at_boot_ms > Io.Clock.boot.now(io).toMilliseconds()) continue;
                for (0..2) |index| {
                    if (self.config.?.port(index) == 0 or !self.due(io, index)) continue;
                    try self.map(io, index);
                    if (self.recreate_at_boot_ms > Io.Clock.boot.now(io).toMilliseconds()) break;
                }
            }
            const current = Io.Clock.boot.now(io).toMilliseconds();
            const next = self.next_renewal(io, current);
            try io.sleep(.fromMilliseconds(@max(1, next - current)), .boot);
        }
    }

    fn next_renewal(self: *Service, io: Io, now: i64) i64 {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        var result: i64 = std.math.maxInt(i64);
        for (self.state.leases, 0..) |optional, index| {
            if (self.config.?.port(index) == 0) continue;
            const lease = optional orelse return now;
            result = @min(result, lease.renew_at_boot_ms);
        }
        return result;
    }

    fn due(self: *Service, io: Io, index: usize) bool {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const lease = self.state.leases[index] orelse return true;
        return Io.Clock.boot.now(io).toMilliseconds() >= lease.renew_at_boot_ms;
    }

    fn exchange(
        self: *Service,
        io: Io,
        request: wire.Request,
        options: client_module.Options,
    ) !client_module.Exchange {
        defer self.capture_traffic(io);
        const result = try self.client.?.exchange(io, request, options);
        if (result.response == .failure) {
            self.mutex.lockUncancelable(io);
            self.state.status.gateway_result = result.response.failure.result_code;
            self.mutex.unlock(io);
            return error.NatPmpGatewayRefused;
        }
        return result;
    }

    fn refresh_address(self: *Service, io: Io) !void {
        const options: client_module.Options = .{ .attempts = self.config.?.attempts };
        const result = try self.exchange(io, .external_address, options);
        const address = result.response.external_address;
        try self.observe_epoch(io, address.epoch_seconds, result.window.received_boot_ms);
        self.mutex.lockUncancelable(io);
        if (self.state.status.external_address) |previous| {
            if (!std.mem.eql(u8, &previous, &address.address)) {
                self.state.leases = @splat(null);
                self.state.status.phase = .mapping;
            }
        }
        self.state.status.external_address = address.address;
        self.mutex.unlock(io);
    }

    fn map(self: *Service, io: Io, index: usize) !void {
        self.mutex.lockUncancelable(io);
        const existing = self.state.leases[index];
        const preferred = self.state.preferred_ports[index];
        self.state.attempted[index] = true;
        self.mutex.unlock(io);
        const request: wire.MappingRequest = if (existing) |lease| lease.renewal() else .{
            .protocol = protocol_at(index),
            .internal_port = self.config.?.port(index),
            .external_port = if (preferred != 0) preferred else self.config.?.port(index),
            .lifetime_seconds = self.config.?.lifetime_seconds,
        };
        const options: client_module.Options = .{ .attempts = self.config.?.attempts };
        const result = try self.exchange(io, .{ .mapping = request }, options);
        const grant = result.response.mapping;
        try self.observe_epoch(io, grant.epoch_seconds, result.window.received_boot_ms);
        const lease = try leases.Lease.init(request, grant, result.window);
        self.mutex.lockUncancelable(io);
        self.state.leases[index] = lease;
        self.state.preferred_ports[index] = grant.external_port;
        var complete = true;
        for (self.state.leases, 0..) |value, position| {
            if (self.config.?.port(position) == 0) continue;
            if (value == null or !value.?.valid(result.window.received_boot_ms)) complete = false;
        }
        self.state.status.phase = if (complete) .mapped else .mapping;
        self.mutex.unlock(io);
    }

    fn observe_epoch(self: *Service, io: Io, seconds: u32, now: i64) !void {
        if (!try self.epoch.observe(seconds, now)) return;
        const delay = try recreate_delay_ms(io);
        self.recreate_at_boot_ms = try std.math.add(i64, now, delay);
        self.mutex.lockUncancelable(io);
        self.state.leases = @splat(null);
        self.state.status.phase = .mapping;
        self.state.status.restarts +|= 1;
        self.mutex.unlock(io);
    }

    fn delete_attempted(self: *Service, io: Io, finish_boot_ms: i64) void {
        const config = self.config orelse return;
        for (0..2) |index| {
            self.mutex.lockUncancelable(io);
            const attempted = self.state.attempted[index];
            self.mutex.unlock(io);
            if (!attempted) continue;
            self.delete_one(io, index, config.port(index), finish_boot_ms) catch |err| {
                self.mutex.lockUncancelable(io);
                self.state.status.cleanup_failure = err;
                self.mutex.unlock(io);
                if (err == error.Canceled) return;
                continue;
            };
            self.mutex.lockUncancelable(io);
            self.state.attempted[index] = false;
            self.state.leases[index] = null;
            self.mutex.unlock(io);
        }
    }

    fn delete_one(
        self: *Service,
        io: Io,
        index: usize,
        port: u16,
        finish_boot_ms: i64,
    ) !void {
        defer self.capture_traffic(io);
        const result = try self.client.?.exchange(io, .{ .mapping = .{
            .protocol = protocol_at(index),
            .internal_port = port,
            .lifetime_seconds = 0,
        } }, .{ .attempts = 1, .finish_boot_ms = finish_boot_ms });
        if (result.response == .failure) {
            self.mutex.lockUncancelable(io);
            self.state.status.cleanup_gateway_result = result.response.failure.result_code;
            self.mutex.unlock(io);
            return error.NatPmpGatewayRefused;
        }
    }

    fn capture_traffic(self: *Service, io: Io) void {
        self.mutex.lockUncancelable(io);
        self.state.status.traffic = self.client.?.traffic;
        self.mutex.unlock(io);
    }

    fn fail(self: *Service, io: Io, failure: anyerror) void {
        self.mutex.lockUncancelable(io);
        self.state.status.phase = .failed;
        self.state.status.failure = failure;
        self.mutex.unlock(io);
    }
};

fn protocol_at(index: usize) wire.Protocol {
    return if (index == 0) .udp else .tcp;
}

fn recreate_delay_ms(io: Io) !u16 {
    const values = 5001;
    const limit = std.math.maxInt(u32) / values * values;
    for (0..8) |_| {
        var bytes: [4]u8 = undefined;
        io.random(&bytes);
        const value = std.mem.readInt(u32, &bytes, .little);
        if (value < limit) return @intCast(value % values);
    }
    return error.NatPmpRandomExhausted;
}
