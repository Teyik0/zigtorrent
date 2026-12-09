const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const natpmp = @import("../natpmp/service.zig");
const pcp = @import("../pcp/service.zig");
const upnp = @import("../upnp/service.zig");
const upnp_client = @import("../upnp/client.zig");
const ssdp = @import("../upnp/ssdp.zig");
const routes = @import("../net/interfaces_gateway.zig");
const external_module = @import("../tracker/external_address.zig");

pub const providers_count = 3;
pub const upnp_url_bytes_max = 1024;
pub const poll_interval_ms = 250;
pub const upnp_retry_interval_ms = 10000;
pub const stop_budget_ms = 500;
pub const retire_budget_ms = 3000;
pub const vote_refresh_interval_ms = 10 * 60 * 1000;
pub const natpmp_probe_attempts = 4;
pub const pcp_probe_attempts = 2;
pub const fallback_order = [providers_count]Provider{ .pcp, .natpmp, .upnp };
pub const ipv6_route_probe = "2001:4860:4860::8888";

pub const Provider = enum(u8) { natpmp, pcp, upnp };
pub const Protocol = enum(u8) { udp, tcp };
pub const Phase = enum(u8) { stopped, mapping, mapped, failed };
pub const Strategy = enum(u8) { fallback, parallel };

pub const Config = struct {
    gateway: ?Io.net.IpAddress = null,
    local_address: ?Io.net.IpAddress = null,
    gateway6: ?Io.net.IpAddress = null,
    local_address6: ?Io.net.IpAddress = null,
    tcp_port: u16 = 0,
    udp_port: u16 = 0,
    lifetime_seconds: u32 = 3600,
    upnp_lifetime_seconds: u32 = 3600,
    enable_natpmp: bool = true,
    enable_pcp: bool = true,
    enable_upnp: bool = true,
    enable_ipv6: bool = true,
    strategy: Strategy = .fallback,
    natpmp_port: u16 = 5351,
    pcp_port: u16 = 5351,
    upnp_description_url: []const u8 = "",
    ssdp_destination: Io.net.IpAddress = .{
        .ip4 = .{ .bytes = .{ 239, 255, 255, 250 }, .port = 1900 },
    },
    probe_timeout_ms: u32 = 12000,
    retry_interval_ms: u32 = 60000,

    fn enabled(self: Config, provider: Provider) bool {
        return switch (provider) {
            .natpmp => self.enable_natpmp,
            .pcp => self.enable_pcp,
            .upnp => self.enable_upnp,
        };
    }

    fn port(self: Config, protocol_index: usize) u16 {
        return if (protocol_index == 0) self.udp_port else self.tcp_port;
    }
};

pub const Mapping = struct {
    protocol: Protocol,
    internal_port: u16,
    external_port: u16,
    expires_at_boot_ms: i64,
};

pub const ProviderStatus = struct {
    enabled: bool = false,
    phase: Phase = .stopped,
    external_address: ?[4]u8 = null,
    mappings: [2]?Mapping = @splat(null),
    gateway_result: ?u16 = null,
    failure: ?anyerror = null,
    cleanup_failure: ?anyerror = null,
};

pub const Snapshot = struct {
    phase: Phase = .stopped,
    providers: [providers_count]ProviderStatus = @splat(.{}),
    external_address: ?[4]u8 = null,
    votes_published: u64 = 0,
    vote_failures: u64 = 0,
    renewals: u64 = 0,
    last_vote_failure: ?anyerror = null,
    strategy: Strategy = .fallback,
    active: ?Provider = null,
    gateway: ?Io.net.IpAddress = null,
    local_address: ?Io.net.IpAddress = null,
    gateway6: ?Io.net.IpAddress = null,
    ipv6: ProviderStatus = .{},
    external_address6: ?[16]u8 = null,
    upnp_gateway: ?Io.net.IpAddress = null,
};

const UpnpState = struct {
    service: upnp.Service = .{},
    stale: ?upnp.Service = null,
    published: upnp.Snapshot = .{},
    next_attempt_boot_ms: i64 = 0,
    active: bool = false,
};

const Ledger = struct {
    votes_published: u64 = 0,
    vote_failures: u64 = 0,
    renewals: u64 = 0,
    last_vote_failure: ?anyerror = null,
    voted: [providers_count + 1]?[16]u8 = @splat(null),
    voted_at_boot_ms: [providers_count + 1]i64 = @splat(0),
    expiries_boot_ms: [providers_count + 1][2]i64 = @splat(@splat(0)),
};

const Resolved = struct {
    gateway: Io.net.IpAddress,
    local: Io.net.IpAddress,
    gateway6: ?Io.net.IpAddress = null,
    local6: ?Io.net.IpAddress = null,
};

const Stage = struct {
    index: usize = 0,
    started_boot_ms: i64 = 0,
    committed: bool = false,
    retry_boot_ms: ?i64 = null,
};

const Locator = struct {
    located: bool = false,
    gateway: ?Io.net.IpAddress = null,
    retry_boot_ms: i64 = 0,
    location: [2 * ssdp.location_bytes_max]u8 = undefined,
    url: [ssdp.location_bytes_max]u8 = undefined,
    url_len: usize = 0,
};

const host_keys = [providers_count + 1][]const u8{ "natpmp", "pcp", "upnp", "pcp6" };

pub const Service = struct {
    lifecycle_mutex: Io.Mutex = .init,
    mutex: Io.Mutex = .init,
    natpmp: natpmp.Service = .{},
    pcp: pcp.Service = .{},
    pcp6: pcp.Service = .{},
    upnp_states: [2]UpnpState = @splat(.{}),
    upnp_workspace: upnp.Workspace = .{},
    upnp_url: [upnp_url_bytes_max]u8 = undefined,
    upnp_url_len: usize = 0,
    locator: Locator = .{},
    route_buffer: [routes.bytes_max]u8 = undefined,
    config: ?Config = null,
    resolved: ?Resolved = null,
    external: ?*external_module.ExternalAddress = null,
    future: ?Io.Future(void) = null,
    running: bool = false,
    stopping: std.atomic.Value(bool) = .init(false),
    admitted: [providers_count]bool = @splat(false),
    admitted6: bool = false,
    retired: [providers_count]?ProviderStatus = @splat(null),
    failure6: ?anyerror = null,
    stage: Stage = .{},
    ledger: Ledger = .{},
    stopped_status: Snapshot = .{},

    pub fn start(
        self: *Service,
        io: Io,
        config: Config,
        external: ?*external_module.ExternalAddress,
    ) !Snapshot {
        try self.lifecycle_mutex.lock(io);
        defer self.lifecycle_mutex.unlock(io);
        if (self.running) return error.PortMappingAlreadyRunning;
        return self.start_locked(io, config, external);
    }

    pub fn update_ports(self: *Service, io: Io, tcp_port: u16, udp_port: u16) !Snapshot {
        try self.lifecycle_mutex.lock(io);
        defer self.lifecycle_mutex.unlock(io);
        if (!self.running) return error.PortMappingNotRunning;
        var config = self.config.?;
        if (config.tcp_port == tcp_port and config.udp_port == udp_port)
            return self.snapshot(io);
        var url: [upnp_url_bytes_max]u8 = undefined;
        @memcpy(url[0..self.upnp_url_len], self.upnp_url[0..self.upnp_url_len]);
        config.upnp_description_url = url[0..self.upnp_url_len];
        config.tcp_port = tcp_port;
        config.udp_port = udp_port;
        try validate(config);
        const external = self.external;
        self.halt_worker(io);
        _ = self.release(io);
        return self.start_locked(io, config, external);
    }

    fn start_locked(
        self: *Service,
        io: Io,
        config: Config,
        external: ?*external_module.ExternalAddress,
    ) !Snapshot {
        try validate(config);
        self.stopping.store(false, .release);
        const resolved = try self.resolve(io, config);
        @memcpy(self.upnp_url[0..config.upnp_description_url.len], config.upnp_description_url);
        self.upnp_url_len = config.upnp_description_url.len;
        var owned = config;
        owned.upnp_description_url = self.upnp_url[0..self.upnp_url_len];
        self.config = owned;
        self.resolved = resolved;
        self.external = external;
        self.reset_progress(io);
        if (owned.strategy == .parallel) {
            for (std.enums.values(Provider)) |provider| {
                if (owned.enabled(provider)) _ = self.admit(io, provider);
            }
        } else self.enter_stage(io, Io.Clock.boot.now(io).toMilliseconds());
        self.admit_ipv6(io);
        if (!self.any_admitted()) {
            for (self.retired) |retired| if (retired) |status| if (status.failure) |err| {
                self.config = null;
                return err;
            };
            self.config = null;
            return error.InvalidPortMappingOptions;
        }
        self.mutex.lockUncancelable(io);
        self.running = true;
        self.mutex.unlock(io);
        self.future = io.concurrent(run, .{ self, io }) catch |err| {
            _ = self.release(io);
            return err;
        };
        return self.snapshot(io);
    }

    fn reset_progress(self: *Service, io: Io) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.admitted = @splat(false);
        self.admitted6 = false;
        self.retired = @splat(null);
        self.failure6 = null;
        self.stage = .{};
        self.ledger = .{};
        self.locator.located = self.upnp_url_len != 0;
        self.locator.gateway = if (self.upnp_url_len != 0) self.resolved.?.gateway else null;
        self.locator.retry_boot_ms = 0;
        for (&self.upnp_states) |*state| state.* = .{ .stale = state.stale };
    }

    fn any_admitted(self: *const Service) bool {
        for (self.admitted) |value| if (value) return true;
        return self.admitted6;
    }

    fn resolve(self: *Service, io: Io, config: Config) !Resolved {
        var discovered: routes.Routes = .{};
        if (config.gateway == null)
            discovered = try routes.discover(io, &self.route_buffer);
        const gateway = config.gateway orelse
            (discovered.ip4 orelse return error.GatewayNotFound).address;
        if (gateway != .ip4) return error.AddressFamilyUnsupported;
        const local = config.local_address orelse try routes.local_address_toward(gateway);
        if (local != .ip4) return error.AddressFamilyUnsupported;
        var result: Resolved = .{ .gateway = gateway, .local = local };
        if (!config.enable_ipv6 or !config.enable_pcp) return result;
        const gateway6 = config.gateway6 orelse automatic: {
            if (config.gateway != null) return result;
            break :automatic (discovered.ip6 orelse return result).address;
        };
        const local6 = config.local_address6 orelse
            local_toward_ipv6(config.gateway6 != null, gateway6) orelse return result;
        const port6 = if (gateway6.getPort() != 0) gateway6.getPort() else config.pcp_port;
        result.gateway6 = with_port(gateway6, port6);
        result.local6 = with_port(local6, 0);
        return result;
    }

    pub fn snapshot(self: *Service, io: Io) !Snapshot {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        if (!self.running) return self.stopped_status;
        return self.compose_locked(io);
    }

    pub fn stop(self: *Service, io: Io) !Snapshot {
        try self.lifecycle_mutex.lock(io);
        defer self.lifecycle_mutex.unlock(io);
        if (!self.running) return self.snapshot(io);
        self.halt_worker(io);
        return self.release(io);
    }

    fn halt_worker(self: *Service, io: Io) void {
        self.stopping.store(true, .release);
        if (self.future) |*future| future.cancel(io);
        self.future = null;
    }

    fn check_stopping(self: *const Service, io: Io) Io.Cancelable!void {
        try io.checkCancel();
        if (self.stopping.load(.acquire)) return error.Canceled;
    }

    fn release(self: *Service, io: Io) Snapshot {
        const config = self.config.?;
        var final: Snapshot = .{ .strategy = config.strategy };
        for (&final.providers, 0..) |*status, index|
            status.enabled = config.enabled(@fromBackingInt(@intCast(index)));
        self.mutex.lockUncancelable(io);
        self.running = false;
        self.stopped_status = final;
        const admitted = self.admitted;
        const retired = self.retired;
        self.admitted = @splat(false);
        self.mutex.unlock(io);
        const finish_ms = Io.Clock.boot.now(io).toMilliseconds() + stop_budget_ms;
        for (std.enums.values(Provider), 0..) |provider, index| {
            if (!config.enabled(provider)) continue;
            final.providers[index] = if (admitted[index])
                self.halt(io, provider, finish_ms)
            else
                retired[index] orelse .{ .enabled = true };
            final.providers[index].enabled = true;
        }
        if (self.admitted6) final.ipv6 = self.halt_ipv6(io, finish_ms);
        for (&final.providers) |*status| clear_visible(status);
        clear_visible(&final.ipv6);
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        final.votes_published = self.ledger.votes_published;
        final.vote_failures = self.ledger.vote_failures;
        final.renewals = self.ledger.renewals;
        final.last_vote_failure = self.ledger.last_vote_failure;
        self.admitted6 = false;
        self.stopped_status = final;
        self.config = null;
        return final;
    }

    fn halt(self: *Service, io: Io, provider: Provider, finish_ms: i64) ProviderStatus {
        var status: ProviderStatus = switch (provider) {
            .natpmp => if (self.natpmp.stop_before(io, finish_ms)) |stopped|
                from_natpmp(stopped)
            else |err|
                .{ .cleanup_failure = err },
            .pcp => if (self.pcp.stop_before(io, finish_ms)) |stopped|
                from_pcp(stopped)
            else |err|
                .{ .cleanup_failure = err },
            .upnp => self.halt_upnp(io, finish_ms),
        };
        status.enabled = true;
        return status;
    }

    fn halt_upnp(self: *Service, io: Io, finish_ms: i64) ProviderStatus {
        var published: [2]upnp.Snapshot = undefined;
        var active: [2]bool = undefined;
        var limit_ms = finish_ms;
        for (&self.upnp_states, 0..) |*state, index| {
            active[index] = state.active;
            published[index] = .{};
            if (!state.active) continue;
            published[index] = state.service.stop(io, &self.upnp_workspace, limit_ms);
            if (published[index].cleanup_failure != null and state.service.attempted)
                state.stale = state.service;
            if (canceled(published[index].cleanup_failure)) limit_ms = 0;
            state.active = false;
        }
        return from_upnp(published, active, Io.Clock.boot.now(io).toMilliseconds());
    }

    fn halt_ipv6(self: *Service, io: Io, finish_ms: i64) ProviderStatus {
        var status: ProviderStatus = if (self.pcp6.stop_before(io, finish_ms)) |stopped|
            from_pcp6(stopped).status
        else |err|
            .{ .cleanup_failure = err };
        status.enabled = true;
        return status;
    }

    fn admit(self: *Service, io: Io, provider: Provider) bool {
        const config = self.config.?;
        const index = @backingInt(provider);
        const outcome: anyerror!void = switch (provider) {
            .natpmp => if (self.natpmp.start(io, self.natpmp_config())) |_| {} else |err| err,
            .pcp => if (self.pcp.start(io, self.pcp_config())) |_| {} else |err| err,
            .upnp => self.admit_upnp(config),
        };
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (outcome) |_| {
            self.admitted[index] = true;
            self.retired[index] = null;
            return true;
        } else |err| {
            self.retired[index] = .{ .enabled = true, .phase = .failed, .failure = err };
            return false;
        }
    }

    fn admit_upnp(self: *Service, config: Config) !void {
        if (config.upnp_description_url.len != 0)
            _ = try upnp_client.validate_url(config.upnp_description_url, self.resolved.?.gateway);
        for (&self.upnp_states, 0..) |*state, index| state.* = .{
            .active = config.port(index) != 0,
            .stale = state.stale,
        };
    }

    fn admit_ipv6(self: *Service, io: Io) void {
        const resolved = self.resolved.?;
        const gateway6 = resolved.gateway6 orelse return;
        const local6 = resolved.local6 orelse return;
        const config = self.config.?;
        const started = self.pcp6.start(io, .{
            .gateway = gateway6,
            .local_address = local6,
            .client_address = local6.ip6.bytes,
            .tcp_port = config.tcp_port,
            .udp_port = config.udp_port,
            .lifetime_seconds = config.lifetime_seconds,
        });
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (started) |_| {
            self.admitted6 = true;
        } else |err| self.failure6 = err;
    }

    fn enter_stage(self: *Service, io: Io, now: i64) void {
        const config = self.config.?;
        while (self.stage.index < fallback_order.len) : (self.stage.index += 1) {
            const provider = fallback_order[self.stage.index];
            if (!config.enabled(provider)) continue;
            if (!self.admit(io, provider)) continue;
            self.stage.started_boot_ms = now;
            self.stage.committed = false;
            return;
        }
        self.stage.retry_boot_ms = now + config.retry_interval_ms;
    }

    fn run(self: *Service, io: Io) void {
        self.work(io) catch {};
    }

    fn work(self: *Service, io: Io) !void {
        while (true) {
            try self.check_stopping(io);
            if (self.admitted[2]) try self.drive_upnp_all(io);
            if (self.config.?.strategy == .fallback) try self.advance(io);
            self.publish(io);
            try io.sleep(.fromMilliseconds(poll_interval_ms), .boot);
        }
    }

    fn advance(self: *Service, io: Io) !void {
        try self.check_stopping(io);
        const now = Io.Clock.boot.now(io).toMilliseconds();
        if (self.stage.retry_boot_ms) |retry| {
            if (now < retry) return;
            self.mutex.lockUncancelable(io);
            self.retired = @splat(null);
            self.mutex.unlock(io);
            self.stage = .{};
            self.enter_stage(io, now);
            return;
        }
        const provider = fallback_order[self.stage.index];
        const status = self.live_status(io, provider);
        if (status.phase == .mapped) {
            self.stage.committed = true;
            return;
        }
        const elapsed = now - self.stage.started_boot_ms;
        const config = self.config.?;
        const probing = !self.stage.committed;
        const expired = probing and elapsed >= config.probe_timeout_ms;
        const refused = probing and status.failure != null;
        if (status.phase != .failed and !expired and !refused) return;
        self.retire(io, provider, status.failure orelse error.PortMappingProbeTimeout);
        try self.check_stopping(io);
        self.stage.index += 1;
        self.enter_stage(io, now);
    }

    fn live_status(self: *Service, io: Io, provider: Provider) ProviderStatus {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return self.statuses_locked(io)[@backingInt(provider)];
    }

    fn retire(self: *Service, io: Io, provider: Provider, failure: anyerror) void {
        const index = @backingInt(provider);
        self.mutex.lockUncancelable(io);
        self.admitted[index] = false;
        self.retired[index] = .{ .enabled = true, .phase = .failed, .failure = failure };
        self.mutex.unlock(io);
        const finish_ms = Io.Clock.boot.now(io).toMilliseconds() + retire_budget_ms;
        var status = self.halt(io, provider, finish_ms);
        clear_visible(&status);
        status.phase = .failed;
        status.failure = status.failure orelse failure;
        if (provider == .upnp) {
            self.locator.located = self.upnp_url_len != 0;
            self.locator.retry_boot_ms = 0;
        }
        self.mutex.lockUncancelable(io);
        self.retired[index] = status;
        self.mutex.unlock(io);
    }

    fn drive_upnp_all(self: *Service, io: Io) !void {
        if (!self.locator.located) try self.locate_upnp(io);
        if (!self.locator.located) return;
        for (0..2) |index| try self.drive_upnp(io, index);
    }

    fn locate_upnp(self: *Service, io: Io) !void {
        const now = Io.Clock.boot.now(io).toMilliseconds();
        if (now < self.locator.retry_boot_ms) return;
        const config = self.config.?;
        const resolved = self.resolved.?;
        const found = ssdp.discover(io, .{
            .gateway = resolved.gateway,
            .local_address = resolved.local,
            .destination = config.ssdp_destination,
        }, &self.locator.location) catch |err| {
            if (err == error.Canceled) return err;
            self.locator.retry_boot_ms = now + upnp_retry_interval_ms;
            self.mutex.lockUncancelable(io);
            defer self.mutex.unlock(io);
            for (&self.upnp_states) |*state| {
                if (!state.active) continue;
                state.published = .{ .phase = .failed, .failure = err };
            }
            return;
        };
        if (found.location.len > self.locator.url.len) return error.LocationTooLong;
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        @memcpy(self.locator.url[0..found.location.len], found.location);
        self.locator.url_len = found.location.len;
        self.locator.gateway = .{ .ip4 = found.responder };
        self.locator.located = true;
    }

    fn drive_upnp(self: *Service, io: Io, index: usize) !void {
        const state = &self.upnp_states[index];
        if (!state.active) return;
        try self.check_stopping(io);
        try self.discard_stale(io, state);
        const now = Io.Clock.boot.now(io).toMilliseconds();
        if (now < state.next_attempt_boot_ms) return;
        self.mutex.lockUncancelable(io);
        state.published.phase = .mapping;
        state.published.external_address = null;
        state.published.external_port = null;
        self.mutex.unlock(io);
        const fresh = !state.service.attempted;
        if (fresh) state.service = .{};
        const outcome = if (fresh)
            state.service.start(io, self.upnp_config(index), &self.upnp_workspace)
        else if (state.service.refresh(io, &self.upnp_workspace)) |_|
            state.service.snapshot(io)
        else |err|
            err;
        if (outcome) |status| {
            state.service.status.failure = null;
            const half_ms = @divTrunc(status.expires_at_boot_ms - status.obtained_at_boot_ms, 2);
            state.next_attempt_boot_ms = status.obtained_at_boot_ms + @max(1000, half_ms);
        } else |err| {
            state.next_attempt_boot_ms = now + upnp_retry_interval_ms;
            if (err == error.Canceled) return err;
        }
        self.mutex.lockUncancelable(io);
        state.published = state.service.snapshot(io);
        self.mutex.unlock(io);
    }

    fn discard_stale(self: *Service, io: Io, state: *UpnpState) !void {
        if (state.stale == null) return;
        const finish_ms = Io.Clock.boot.now(io).toMilliseconds() + retire_budget_ms;
        const stopped = state.stale.?.stop(io, &self.upnp_workspace, finish_ms);
        if (canceled(stopped.cleanup_failure)) return error.Canceled;
        state.stale = null;
    }

    fn upnp_config(self: *const Service, index: usize) upnp.Config {
        const config = self.config.?;
        const port = config.port(index);
        return .{
            .gateway = self.locator.gateway.?,
            .description_url = if (self.upnp_url_len != 0)
                self.upnp_url[0..self.upnp_url_len]
            else
                self.locator.url[0..self.locator.url_len],
            .mapping = .{
                .protocol = if (index == 0) .udp else .tcp,
                .internal_port = port,
                .external_port = port,
                .internal_address = self.resolved.?.local.ip4.bytes,
                .lifetime_seconds = config.upnp_lifetime_seconds,
            },
        };
    }

    fn publish(self: *Service, io: Io) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (!self.running) return;
        const statuses = self.statuses_locked(io);
        const now = Io.Clock.boot.now(io).toMilliseconds();
        for (statuses, 0..) |status, index| {
            self.count_renewals(status, index);
            const address = status.external_address orelse continue;
            if (status.phase != .mapped) continue;
            self.consider_vote(io, index, .{ .ipv4 = address }, now);
        }
        if (!self.admitted6) return;
        const ipv6 = from_pcp6(self.pcp6.snapshot(io));
        self.count_renewals(ipv6.status, providers_count);
        if (ipv6.status.phase != .mapped) return;
        const address = ipv6.address orelse return;
        self.consider_vote(io, providers_count, .{ .ipv6 = address }, now);
    }

    fn consider_vote(self: *Service, io: Io, index: usize, address: Vote, now: i64) void {
        var key: [16]u8 = @splat(0);
        switch (address) {
            .ipv4 => |bytes| @memcpy(key[0..4], &bytes),
            .ipv6 => |bytes| key = bytes,
        }
        const previous = self.ledger.voted[index];
        const changed = previous == null or !std.mem.eql(u8, &previous.?, &key);
        if (!changed and now - self.ledger.voted_at_boot_ms[index] < vote_refresh_interval_ms)
            return;
        self.ledger.voted[index] = key;
        self.ledger.voted_at_boot_ms[index] = now;
        self.vote(io, host_keys[index], address) catch |err| {
            self.ledger.vote_failures +|= 1;
            self.ledger.last_vote_failure = err;
            return;
        };
        self.ledger.votes_published +|= 1;
    }

    fn vote(self: *Service, io: Io, host: []const u8, address: Vote) !void {
        const shared = self.external orelse return;
        switch (address) {
            .ipv4 => |bytes| {
                if (!public_ipv4(bytes)) return error.PortMappingPrivateAddress;
                try shared.vote(io, host, .{ .ipv4 = bytes });
            },
            .ipv6 => |bytes| {
                if (!routes.global_unicast(bytes)) return error.PortMappingPrivateAddress;
                try shared.vote(io, host, .{ .ipv6 = bytes });
            },
        }
    }

    fn count_renewals(self: *Service, status: ProviderStatus, index: usize) void {
        for (status.mappings, 0..) |optional, protocol| {
            const mapping = optional orelse continue;
            const previous = self.ledger.expiries_boot_ms[index][protocol];
            if (previous != 0 and mapping.expires_at_boot_ms > previous)
                self.ledger.renewals +|= 1;
            self.ledger.expiries_boot_ms[index][protocol] = mapping.expires_at_boot_ms;
        }
    }

    fn statuses_locked(self: *Service, io: Io) [providers_count]ProviderStatus {
        const config = self.config.?;
        var result: [providers_count]ProviderStatus = @splat(.{});
        if (self.admitted[0]) result[0] = from_natpmp(self.natpmp.snapshot(io));
        if (self.admitted[1]) result[1] = from_pcp(self.pcp.snapshot(io));
        if (self.admitted[2]) {
            const published: [2]upnp.Snapshot = .{
                self.upnp_states[0].published,
                self.upnp_states[1].published,
            };
            const active = .{ self.upnp_states[0].active, self.upnp_states[1].active };
            result[2] = from_upnp(published, active, Io.Clock.boot.now(io).toMilliseconds());
        }
        for (&result, 0..) |*status, index| {
            if (!self.admitted[index]) if (self.retired[index]) |retired| {
                status.* = retired;
            };
            status.enabled = config.enabled(@fromBackingInt(@intCast(index)));
            if (!status.enabled) status.* = .{};
        }
        return result;
    }

    fn compose_locked(self: *Service, io: Io) Snapshot {
        const resolved = self.resolved.?;
        var result: Snapshot = .{
            .providers = self.statuses_locked(io),
            .votes_published = self.ledger.votes_published,
            .vote_failures = self.ledger.vote_failures,
            .renewals = self.ledger.renewals,
            .last_vote_failure = self.ledger.last_vote_failure,
            .strategy = self.config.?.strategy,
            .gateway = resolved.gateway,
            .local_address = resolved.local,
            .gateway6 = resolved.gateway6,
            .upnp_gateway = self.locator.gateway,
        };
        self.compose_ipv6_locked(io, &result);
        if (result.strategy == .fallback and self.stage.retry_boot_ms == null)
            result.active = fallback_order[self.stage.index];
        var enabled: u8 = 0;
        var failed: u8 = 0;
        result.phase = .mapping;
        for (result.providers) |status| {
            if (!status.enabled) continue;
            enabled += 1;
            if (status.phase == .failed) failed += 1;
            if (status.phase != .mapped) continue;
            result.phase = .mapped;
            if (result.external_address == null) result.external_address = status.external_address;
        }
        if (result.phase != .mapped and enabled != 0 and failed == enabled) result.phase = .failed;
        return result;
    }

    fn compose_ipv6_locked(self: *Service, io: Io, result: *Snapshot) void {
        if (self.admitted6) {
            const ipv6 = from_pcp6(self.pcp6.snapshot(io));
            result.ipv6 = ipv6.status;
            result.ipv6.enabled = true;
            if (ipv6.status.phase == .mapped) result.external_address6 = ipv6.address;
        } else if (self.failure6) |failure| {
            result.ipv6 = .{ .enabled = true, .phase = .failed, .failure = failure };
        }
    }

    fn natpmp_config(self: *const Service) natpmp.Config {
        const config = self.config.?;
        const resolved = self.resolved.?;
        return .{
            .gateway = with_port(resolved.gateway, config.natpmp_port),
            .local_address = with_port(resolved.local, 0),
            .tcp_port = config.tcp_port,
            .udp_port = config.udp_port,
            .lifetime_seconds = config.lifetime_seconds,
            .attempts = if (config.strategy == .fallback) natpmp_probe_attempts else 9,
        };
    }

    fn pcp_config(self: *const Service) pcp.Config {
        const config = self.config.?;
        const resolved = self.resolved.?;
        var client: [16]u8 = @splat(0);
        client[10] = 255;
        client[11] = 255;
        @memcpy(client[12..16], &resolved.local.ip4.bytes);
        return .{
            .gateway = with_port(resolved.gateway, config.pcp_port),
            .local_address = with_port(resolved.local, 0),
            .client_address = client,
            .tcp_port = config.tcp_port,
            .udp_port = config.udp_port,
            .lifetime_seconds = config.lifetime_seconds,
            .attempts = if (config.strategy == .fallback) pcp_probe_attempts else 4,
        };
    }
};

const Vote = union(enum) { ipv4: [4]u8, ipv6: [16]u8 };

fn local_toward_ipv6(explicit: bool, gateway6: Io.net.IpAddress) ?Io.net.IpAddress {
    if (explicit) return routes.local_address_toward(gateway6) catch null;
    const probe = Io.net.IpAddress.parseIp6(ipv6_route_probe, 0) catch return null;
    const local = routes.local_address_toward(probe) catch return null;
    if (local != .ip6 or !routes.global_unicast(local.ip6.bytes)) return null;
    return local;
}

pub fn unanswered(failure: anyerror) bool {
    return failure == error.Timeout or failure == error.NoResponse or
        failure == error.NatPmpNoResponse;
}

fn canceled(failure: ?anyerror) bool {
    return (failure orelse return false) == error.Canceled;
}

fn clear_visible(status: *ProviderStatus) void {
    status.phase = if (status.phase == .failed) .failed else .stopped;
    status.external_address = null;
    status.mappings = @splat(null);
}

fn validate(config: Config) !void {
    if (!config.enable_natpmp and !config.enable_pcp and !config.enable_upnp)
        return error.InvalidPortMappingOptions;
    if ((config.tcp_port == 0 and config.udp_port == 0) or config.lifetime_seconds == 0)
        return error.InvalidPortMappingOptions;
    if (config.gateway) |gateway| if (gateway != .ip4) return error.AddressFamilyUnsupported;
    if (config.local_address) |local| if (local != .ip4) return error.AddressFamilyUnsupported;
    if (config.gateway6) |gateway| if (gateway != .ip6) return error.AddressFamilyUnsupported;
    if (config.local_address6) |local| if (local != .ip6) return error.AddressFamilyUnsupported;
    if ((config.enable_natpmp and config.natpmp_port == 0) or
        (config.enable_pcp and config.pcp_port == 0)) return error.InvalidPortMappingOptions;
    if (config.upnp_description_url.len > upnp_url_bytes_max)
        return error.InvalidPortMappingOptions;
    if (config.probe_timeout_ms == 0 or config.retry_interval_ms == 0)
        return error.InvalidPortMappingOptions;
    if (config.ssdp_destination != .ip4) return error.AddressFamilyUnsupported;
    const local = config.local_address orelse return;
    const unspecified = std.mem.allEqual(u8, &local.ip4.bytes, 0);
    if ((config.enable_pcp or config.enable_upnp) and unspecified)
        return error.InvalidPortMappingOptions;
}

fn with_port(address: Io.net.IpAddress, port: u16) Io.net.IpAddress {
    var result = address;
    result.setPort(port);
    return result;
}

fn visible(failure: ?anyerror) ?anyerror {
    const value = failure orelse return null;
    return if (value == error.Canceled) null else value;
}

fn from_natpmp(source: natpmp.Snapshot) ProviderStatus {
    var result: ProviderStatus = .{
        .phase = switch (source.phase) {
            .stopped => .stopped,
            .mapping => .mapping,
            .mapped => .mapped,
            .failed => .failed,
        },
        .gateway_result = source.gateway_result orelse source.cleanup_gateway_result,
        .failure = visible(source.failure),
        .cleanup_failure = source.cleanup_failure,
    };
    for (source.mappings, 0..) |optional, index| {
        const mapping = optional orelse continue;
        result.mappings[index] = .{
            .protocol = @fromBackingInt(@intCast(index)),
            .internal_port = mapping.internal_port,
            .external_port = mapping.external_port,
            .expires_at_boot_ms = mapping.expires_at_boot_ms,
        };
        result.external_address = source.external_address;
    }
    if (result.phase == .mapped and result.external_address == null) result.phase = .mapping;
    if (result.phase == .failed and result.failure == null)
        result.failure = error.PortMappingProviderFailed;
    return result;
}

fn pcp_base(source: pcp.Snapshot) ProviderStatus {
    var result: ProviderStatus = .{
        .phase = switch (source.phase) {
            .stopped => .stopped,
            .mapping => .mapping,
            .mapped => .mapped,
            .failed => .failed,
        },
        .gateway_result = if (source.gateway_result) |code| @as(u16, code) else null,
        .failure = visible(source.failure),
        .cleanup_failure = source.cleanup_failure,
    };
    for (source.mappings, 0..) |optional, index| {
        const mapping = optional orelse continue;
        result.mappings[index] = .{
            .protocol = @fromBackingInt(@intCast(index)),
            .internal_port = mapping.internal_port,
            .external_port = mapping.external_port,
            .expires_at_boot_ms = mapping.expires_at_boot_ms,
        };
    }
    if (result.phase == .failed and result.failure == null)
        result.failure = error.PortMappingProviderFailed;
    return result;
}

fn from_pcp(source: pcp.Snapshot) ProviderStatus {
    var result = pcp_base(source);
    for (source.mappings) |optional| {
        const mapping = optional orelse continue;
        const bytes = mapping.external_address;
        const mapped_ipv4 = std.mem.allEqual(u8, bytes[0..10], 0) and
            bytes[10] == 255 and bytes[11] == 255;
        if (mapped_ipv4 and result.external_address == null)
            result.external_address = bytes[12..16].*;
    }
    if (result.phase == .mapped and result.external_address == null) result.phase = .mapping;
    return result;
}

const Ipv6Status = struct { status: ProviderStatus, address: ?[16]u8 };

fn from_pcp6(source: pcp.Snapshot) Ipv6Status {
    var result: Ipv6Status = .{ .status = pcp_base(source), .address = null };
    for (source.mappings) |optional| {
        const mapping = optional orelse continue;
        if (result.address == null) result.address = mapping.external_address;
    }
    if (result.status.phase == .mapped and result.address == null)
        result.status.phase = .mapping;
    return result;
}

fn from_upnp(sources: [2]upnp.Snapshot, active: [2]bool, now_boot_ms: i64) ProviderStatus {
    var result: ProviderStatus = .{};
    var active_count: u8 = 0;
    var mapped_count: u8 = 0;
    var failed_count: u8 = 0;
    for (sources, active, 0..) |source, enabled, index| {
        if (!enabled) continue;
        active_count += 1;
        result.failure = result.failure orelse visible(source.failure);
        result.cleanup_failure = result.cleanup_failure orelse source.cleanup_failure;
        result.gateway_result = result.gateway_result orelse source.gateway_result;
        if (source.phase == .failed) failed_count += 1;
        if (source.phase != .mapped or now_boot_ms >= source.expires_at_boot_ms) continue;
        const external_port = source.external_port orelse continue;
        const address = source.external_address orelse continue;
        mapped_count += 1;
        result.external_address = result.external_address orelse address;
        result.mappings[index] = .{
            .protocol = @fromBackingInt(@intCast(index)),
            .internal_port = source.internal_port,
            .external_port = external_port,
            .expires_at_boot_ms = source.expires_at_boot_ms,
        };
    }
    result.phase = if (active_count == 0)
        .stopped
    else if (mapped_count == active_count)
        .mapped
    else if (failed_count != 0 and mapped_count == 0 and result.failure != null)
        .failed
    else
        .mapping;
    return result;
}

pub fn public_ipv4(bytes: [4]u8) bool {
    if (bytes[0] == 0 or bytes[0] == 10 or bytes[0] == 127 or bytes[0] >= 224) return false;
    if (bytes[0] == 100 and bytes[1] & 0xc0 == 64) return false;
    if (bytes[0] == 169 and bytes[1] == 254) return false;
    if (bytes[0] == 172 and bytes[1] & 0xf0 == 16) return false;
    if (bytes[0] == 192 and bytes[1] == 168) return false;
    return true;
}

test "port mapping: public address classification excludes private and special ranges" {
    try std.testing.expect(public_ipv4(.{ 203, 0, 113, 9 }));
    try std.testing.expect(public_ipv4(.{ 8, 8, 8, 8 }));
    for ([_][4]u8{
        .{ 10, 1, 2, 3 },   .{ 127, 0, 0, 1 },  .{ 192, 168, 1, 1 },
        .{ 172, 16, 0, 1 }, .{ 172, 31, 9, 9 }, .{ 169, 254, 1, 1 },
        .{ 100, 64, 0, 1 }, .{ 0, 1, 2, 3 },    .{ 224, 0, 0, 1 },
    }) |bytes| try std.testing.expect(!public_ipv4(bytes));
    try std.testing.expect(public_ipv4(.{ 172, 32, 0, 1 }));
    try std.testing.expect(public_ipv4(.{ 100, 128, 0, 1 }));
}

test "port mapping: invalid options are rejected before any provider starts" {
    const io = testing_io;
    const service = try std.testing.allocator.create(Service);
    defer std.testing.allocator.destroy(service);
    in_place.assign_defaults(@TypeOf(service.*), service);
    const base: Config = .{
        .gateway = .{ .ip4 = .loopback(5351) },
        .local_address = .{ .ip4 = .loopback(0) },
        .tcp_port = 6881,
    };
    var config = base;
    config.enable_natpmp = false;
    config.enable_pcp = false;
    config.enable_upnp = false;
    try std.testing.expectError(error.InvalidPortMappingOptions, service.start(io, config, null));
    config = base;
    config.tcp_port = 0;
    try std.testing.expectError(error.InvalidPortMappingOptions, service.start(io, config, null));
    config = base;
    config.lifetime_seconds = 0;
    try std.testing.expectError(error.InvalidPortMappingOptions, service.start(io, config, null));
    config = base;
    config.probe_timeout_ms = 0;
    try std.testing.expectError(error.InvalidPortMappingOptions, service.start(io, config, null));
    config = base;
    config.gateway = .{ .ip6 = .loopback(5351) };
    try std.testing.expectError(error.AddressFamilyUnsupported, service.start(io, config, null));
    config = base;
    config.gateway6 = .{ .ip4 = .loopback(5351) };
    try std.testing.expectError(error.AddressFamilyUnsupported, service.start(io, config, null));
    config = base;
    config.local_address = .{ .ip4 = .{ .bytes = @splat(0), .port = 0 } };
    try std.testing.expectError(error.InvalidPortMappingOptions, service.start(io, config, null));
    try std.testing.expectError(error.PortMappingNotRunning, service.update_ports(io, 1, 2));
    const stopped = try service.stop(io);
    try std.testing.expectEqual(Phase.stopped, stopped.phase);
    try std.testing.expect(!service.running);
}

test {
    _ = routes;
    _ = @import("port_mapping_test.zig");
}
