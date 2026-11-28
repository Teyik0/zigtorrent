const std = @import("std");
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const mux = @import("../net/utp/multiplexer.zig");
const udp_relay = @import("../net/proxy/udp_relay.zig");
const association_state = @import("../net/proxy/association_state.zig");
const proxy = @import("../net/proxy/root.zig");
const ip_filter = @import("../net/ip_filter_controller.zig");
const utp = @import("../net/utp/stream.zig");
const holepunch_transport = @import("../peer/holepunch/transport.zig");

pub const capacity: mux.Capacity = .{
    .endpoints = 128,
    .pending = 32,
    .tombstones = 32,
    .datagrams = 128 * 16,
};
pub const association_timeout_ms_default: u32 = 10_000;

pub const Region = struct {
    storage: mux.HeapStorage,

    pub fn init(allocator: std.mem.Allocator) !Region {
        return .{ .storage = try mux.HeapStorage.init(allocator, capacity) };
    }

    pub fn deinit(self: *Region, allocator: std.mem.Allocator) void {
        self.storage.deinit(allocator);
        self.* = undefined;
    }
};

pub const Acquire = struct {
    config: proxy.Config,
    region: ?mux.Region = null,
    peer_filter: ?*ip_filter.Controller = null,
    timeout_ms: u32 = association_timeout_ms_default,
    restart_allowed: bool = true,
    tuning_source: ?*mux.TuningSource = null,
};

pub const backoff_ms_min: u32 = 250;
pub const backoff_ms_max: u32 = 30_000;

pub const Snapshot = struct {
    running: bool = false,
    maintained: bool = false,
    proxy_address: ?Io.net.IpAddress = null,
    relay_address: ?Io.net.IpAddress = null,
    local_address: ?Io.net.IpAddress = null,
    opened: u64 = 0,
    failed: u64 = 0,
    last_failure: ?anyerror = null,
    association: association_state.Status = .{},
};

const Current = enum { none, same, other };

pub const Service = struct {
    mutex: Io.Mutex = .init,
    multiplexer: mux.Multiplexer = .{},
    multiplexer_ready: bool = false,
    association: ?udp_relay.Association = null,
    proxy_address: ?Io.net.IpAddress = null,
    options: Acquire = undefined,
    maintainer: ?Io.Future(Io.Cancelable!void) = null,
    opened: u64 = 0,
    failed: u64 = 0,
    last_failure: ?anyerror = null,
    last_error: ?anyerror = null,
    dial_reopening: bool = false,
    dial_attempt_ms: i64 = std.math.minInt(i64) / 2,

    pub fn acquire(self: *Service, io: Io, options: Acquire) !*mux.Multiplexer {
        if (!proxy.exposure(options.config).relayed_utp) return error.ProxyExposureDenied;
        switch (self.current(io, options.config.address)) {
            .same => return &self.multiplexer,
            .other => {
                if (!options.restart_allowed) return error.ProxyRelayBusy;
                self.stop(io);
            },
            .none => {},
        }
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (!self.multiplexer_ready) {
            in_place.assign_defaults(mux.Multiplexer, &self.multiplexer);
            self.multiplexer.reassociate = .{ .context = self, .run = reassociate_on_dial };
            self.multiplexer_ready = true;
        }
        self.options = options;
        if (connect(io, options)) |opened| {
            self.install_locked(io, opened) catch |err| self.note_failure_locked(io, err);
        } else |err| self.note_failure_locked(io, err);
        self.maintainer = io.concurrent(maintain, .{ self, io }) catch |err| {
            self.close_locked(io);
            return err;
        };
        self.proxy_address = options.config.address;
        return &self.multiplexer;
    }

    fn current(self: *Service, io: Io, address: Io.net.IpAddress) Current {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const active = self.proxy_address orelse return .none;
        return if (active.eql(&address)) .same else .other;
    }

    fn install_locked(self: *Service, io: Io, opened: Opened) !void {
        var association = opened.association;
        const options = self.options;
        self.multiplexer.start_bound_options(io, opened.socket, .{
            .tuning_source = options.tuning_source,
            .inbound_filter = .solicited_only,
            .peer_filter = if (options.peer_filter) |filter|
                mux.controller_filter(filter)
            else
                null,
            .region = options.region,
            .relay = association.relay,
        }) catch |err| {
            association.close(io);
            opened.socket.close(io);
            return err;
        };
        self.association = association;
        self.opened +|= 1;
        self.last_failure = null;
    }

    fn note_failure_locked(self: *Service, io: Io, failure: anyerror) void {
        if (failure == error.Canceled) return;
        self.failed +|= 1;
        self.last_failure = error.ProxyUdpAssociateFailed;
        self.last_error = failure;
        self.multiplexer.fail(io, error.ProxyUdpAssociateFailed);
    }

    fn maintain(self: *Service, io: Io) Io.Cancelable!void {
        var retry_ms = backoff_ms_min;
        while (true) {
            if (self.live_control(io)) |control| {
                retry_ms = backoff_ms_min;
                try udp_relay.watch_control(io, control);
                self.lose(io);
                continue;
            }
            try io.sleep(.fromMilliseconds(retry_ms), .awake);
            if (!self.reopen(io)) retry_ms = @min(retry_ms *| 2, backoff_ms_max);
        }
    }

    fn live_control(self: *Service, io: Io) ?Io.net.Stream {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const association = self.association orelse return null;
        return association.control;
    }

    fn lose(self: *Service, io: Io) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.note_failure_locked(io, error.AssociationClosed);
        self.close_locked(io);
    }

    fn reassociate_on_dial(context: *anyopaque, io: Io) bool {
        const self: *Service = @ptrCast(@alignCast(context));
        if (!self.begin_dial_attempt(io)) return self.live_control(io) != null;
        defer self.end_dial_attempt(io);
        return self.reopen(io);
    }

    fn begin_dial_attempt(self: *Service, io: Io) bool {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.association != null or self.proxy_address == null) return false;
        if (self.dial_reopening) return false;
        const current_ms = Io.Clock.awake.now(io).toMilliseconds();
        if (current_ms - self.dial_attempt_ms < backoff_ms_min) return false;
        self.dial_reopening = true;
        self.dial_attempt_ms = current_ms;
        return true;
    }

    fn end_dial_attempt(self: *Service, io: Io) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.dial_reopening = false;
    }

    fn reopen(self: *Service, io: Io) bool {
        self.mutex.lockUncancelable(io);
        const options = self.options;
        self.mutex.unlock(io);
        const result = connect(io, options);
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const opened = result catch |err| {
            if (err == error.Canceled) io.recancel();
            self.note_failure_locked(io, err);
            return false;
        };
        if (self.association != null or self.proxy_address == null) {
            var redundant = opened.association;
            redundant.close(io);
            opened.socket.close(io);
            return self.association != null;
        }
        self.install_locked(io, opened) catch |err| {
            self.note_failure_locked(io, err);
            return false;
        };
        return true;
    }

    fn close_locked(self: *Service, io: Io) void {
        var association = self.association orelse return;
        self.multiplexer.stop(io) catch {};
        association.close(io);
        self.association = null;
    }

    pub fn shared(self: *Service, io: Io) ?*mux.Multiplexer {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return if (self.proxy_address != null) &self.multiplexer else null;
    }

    pub fn stop(self: *Service, io: Io) void {
        self.mutex.lockUncancelable(io);
        var maintainer = self.maintainer;
        self.maintainer = null;
        self.mutex.unlock(io);
        if (maintainer) |*task| task.cancel(io) catch {};
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.close_locked(io);
        self.proxy_address = null;
    }

    pub fn snapshot(self: *Service, io: Io) Snapshot {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const running = self.association != null;
        return .{
            .running = running,
            .maintained = self.proxy_address != null,
            .proxy_address = self.proxy_address,
            .relay_address = if (running) self.association.?.relay.address else null,
            .local_address = if (running) self.multiplexer.address(io) catch null else null,
            .opened = self.opened,
            .failed = self.failed,
            .last_failure = self.last_failure,
            .association = association_state.status(.{
                .maintained = self.proxy_address != null,
                .associated = running,
                .retries = self.failed,
                .last_error = self.last_error,
            }),
        };
    }
};

const Opened = struct { socket: Io.net.Socket, association: udp_relay.Association };

fn connect(io: Io, options: Acquire) !Opened {
    const local: Io.net.IpAddress = switch (options.config.address) {
        .ip4 => .{ .ip4 = .loopback(0) },
        .ip6 => .{ .ip6 = .loopback(0) },
    };
    const any: Io.net.IpAddress = switch (options.config.address) {
        .ip4 => .{ .ip4 = .unspecified(0) },
        .ip6 => .{ .ip6 = .unspecified(0) },
    };
    const bind_address = if (is_loopback(options.config.address)) local else any;
    const socket = try bind_address.bind(io, .{ .mode = .dgram, .protocol = .udp });
    const association = associate(io, socket.address, options) catch |err| {
        socket.close(io);
        return err;
    };
    return .{ .socket = socket, .association = association };
}

fn associate(io: Io, source: Io.net.IpAddress, options: Acquire) !udp_relay.Association {
    const timeout: Io.Timeout = .{ .duration = .{
        .clock = .awake,
        .raw = .fromMilliseconds(options.timeout_ms),
    } };
    return udp_relay.Association.open(io, .{
        .config = options.config,
        .source = source,
        .deadline = timeout.toTimestamp(io) orelse return error.InvalidTimeout,
    });
}

fn is_loopback(address: Io.net.IpAddress) bool {
    return switch (address) {
        .ip4 => |value| value.bytes[0] == 127,
        .ip6 => |value| std.mem.eql(u8, &value.bytes, &(@as([15]u8, @splat(0)) ++ [_]u8{1})),
    };
}

pub const Dial = struct {
    address: Io.net.IpAddress,
    timeout_ms: u32,
    finish_us: u64,
};

pub fn dial(
    io: Io,
    multiplexer: *mux.Multiplexer,
    options: Dial,
    workspace: *utp.Workspace,
) !utp.Stream {
    const plan: holepunch_transport.Plan = .{
        .endpoint = options.address,
        .finish_us = options.finish_us,
        .timeout_ms = options.timeout_ms,
    };
    const handle = holepunch_transport.reserve(io, multiplexer, plan) catch |err| retry: {
        if (!association_failure(err)) return err;
        const hook = multiplexer.reassociate orelse return err;
        if (!hook.run(hook.context, io)) return err;
        break :retry try holepunch_transport.reserve(io, multiplexer, plan);
    };
    return utp.Stream.connect_multiplexer(io, handle, .{
        .timeout_ms = options.timeout_ms,
        .finish_us = options.finish_us,
    }, workspace);
}

fn association_failure(failure: anyerror) bool {
    return switch (failure) {
        error.ProxyUdpAssociateFailed, error.AssociationClosed, error.UtpMuxClosed => true,
        else => false,
    };
}

const udp_fixture = @import("../net/proxy/udp_fixture.zig");
const Runtime = @import("../io/runtime.zig").Runtime;
const transfer_bytes = 8 * 1024;

fn test_config(address: Io.net.IpAddress) proxy.Config {
    return .{
        .address = address,
        .policy = .{ .kind = .socks5, .udp_associate = true },
    };
}

fn test_now_us(io: Io) u64 {
    return @intCast(@divTrunc(Io.Clock.awake.now(io).nanoseconds, 1000));
}

const Harness = struct {
    runtime: *Runtime,
    relay: *udp_fixture.Server,
    service: *Service,

    fn init(options: udp_fixture.Options) !Harness {
        const allocator = std.testing.allocator;
        const runtime = try allocator.create(Runtime);
        errdefer allocator.destroy(runtime);
        try runtime.init();
        errdefer runtime.deinit();
        const relay = try allocator.create(udp_fixture.Server);
        errdefer allocator.destroy(relay);
        relay.* = try udp_fixture.Server.init(runtime.io(), options);
        errdefer relay.deinit(runtime.io());
        try relay.start(runtime.io());
        const service = try allocator.create(Service);
        in_place.assign_defaults(Service, service);
        return .{ .runtime = runtime, .relay = relay, .service = service };
    }

    fn deinit(self: Harness) void {
        self.service.stop(self.runtime.io());
        self.relay.deinit(self.runtime.io());
        self.runtime.deinit();
        std.testing.allocator.destroy(self.service);
        std.testing.allocator.destroy(self.relay);
        std.testing.allocator.destroy(self.runtime);
    }
};

const EchoPeer = struct {
    multiplexer: *mux.Multiplexer,
    workspace: *utp.Workspace,
    bytes: [transfer_bytes]u8 = undefined,
    source: ?Io.net.IpAddress = null,

    fn run(self: *EchoPeer, io: Io) !void {
        const handle = try self.multiplexer.accept(io, test_now_us(io) + 5_000_000);
        var stream = try utp.Stream.from_multiplexer(io, handle, .{
            .timeout_ms = 5000,
        }, self.workspace);
        defer stream.deinit();
        self.source = stream.address;
        try stream.read_all(&self.bytes);
        try stream.write_all(&self.bytes);
        var done: [1]u8 = undefined;
        try stream.read_all(&done);
    }
};

test "swarm uTP relay: dials are encapsulated through the SOCKS5 UDP association" {
    const harness = try Harness.init(.{});
    defer harness.deinit();
    const io = harness.runtime.io();
    const allocator = std.testing.allocator;
    const config = test_config(harness.relay.address());
    const shared_mux = try harness.service.acquire(io, .{ .config = config });
    try std.testing.expect(harness.service.shared(io).? == shared_mux);
    try std.testing.expect(try harness.service.acquire(io, .{ .config = config }) == shared_mux);
    const server_mux = try allocator.create(mux.Multiplexer);
    defer allocator.destroy(server_mux);
    in_place.assign_defaults(mux.Multiplexer, server_mux);
    try server_mux.start(io, .{ .address = .{ .ip4 = .loopback(0) } });
    defer server_mux.stop(io) catch {};
    const workspaces = try allocator.alloc(utp.Workspace, 2);
    defer allocator.free(workspaces);
    const peer = try allocator.create(EchoPeer);
    defer allocator.destroy(peer);
    peer.* = .{ .multiplexer = server_mux, .workspace = &workspaces[0] };
    var serving = try io.concurrent(EchoPeer.run, .{ peer, io });
    defer serving.cancel(io) catch {};
    var stream = try dial(io, shared_mux, .{
        .address = try server_mux.address(io),
        .timeout_ms = 5000,
        .finish_us = test_now_us(io) + 5_000_000,
    }, &workspaces[1]);
    defer stream.deinit();
    var payload: [transfer_bytes]u8 = undefined;
    for (&payload, 0..) |*byte, index| byte.* = @truncate(index *% 13);
    var echo: [transfer_bytes]u8 = undefined;
    try stream.write_all(&payload);
    try stream.read_all(&echo);
    try std.testing.expectEqualSlices(u8, &payload, &echo);
    try stream.write_all("!");
    try serving.await(io);
    const relayed = harness.relay.relay_address(0) orelse return error.TestUnexpectedResult;
    try std.testing.expect(peer.source.?.eql(&relayed));
    try std.testing.expectEqual(@as(u32, 1), harness.relay.counters.associations.load(.acquire));
    const snapshot = harness.service.snapshot(io);
    try std.testing.expect(snapshot.running and snapshot.opened == 1);
}

fn wait_snapshot(service: *Service, io: Io, failed_min: u64, running: bool) !Snapshot {
    for (0..1000) |_| {
        const current = service.snapshot(io);
        if (current.failed >= failed_min and current.running == running) return current;
        try io.sleep(.fromMilliseconds(10), .awake);
    }
    return error.Timeout;
}

test "swarm uTP relay: a refused association keeps the torrent and fails dials closed" {
    const harness = try Harness.init(.{ .refuse_udp = true });
    defer harness.deinit();
    const io = harness.runtime.io();
    const config = test_config(harness.relay.address());
    const relayed = try harness.service.acquire(io, .{ .config = config });
    try std.testing.expect(harness.service.shared(io).? == relayed);
    const snapshot = harness.service.snapshot(io);
    try std.testing.expect(!snapshot.running and snapshot.maintained and snapshot.failed >= 1);
    try std.testing.expectEqual(error.ProxyUdpAssociateFailed, snapshot.last_failure.?);
    try std.testing.expectEqual(association_state.State.retrying, snapshot.association.state);
    try std.testing.expect(snapshot.association.last_error != null);
    try std.testing.expect(snapshot.association.retries >= 1);
    const workspace = try std.testing.allocator.create(utp.Workspace);
    defer std.testing.allocator.destroy(workspace);
    try std.testing.expectError(error.ProxyUdpAssociateFailed, dial(io, relayed, .{
        .address = .{ .ip4 = .loopback(9) },
        .timeout_ms = 500,
        .finish_us = test_now_us(io) + 500_000,
    }, workspace));
    _ = try wait_snapshot(harness.service, io, 2, false);
    harness.relay.set_refusing(false);
    const reopened = try wait_snapshot(harness.service, io, 0, true);
    try std.testing.expect(reopened.opened == 1 and reopened.last_failure == null);
    try std.testing.expectEqual(association_state.State.up, reopened.association.state);
    var tunnel_only = config;
    tunnel_only.policy.udp_associate = false;
    harness.service.stop(io);
    try std.testing.expectError(
        error.ProxyExposureDenied,
        harness.service.acquire(io, .{ .config = tunnel_only }),
    );
}

test "swarm uTP relay: a lost association is re-established with backoff" {
    const harness = try Harness.init(.{});
    defer harness.deinit();
    const io = harness.runtime.io();
    const config = test_config(harness.relay.address());
    const relayed = try harness.service.acquire(io, .{ .config = config });
    try std.testing.expect(harness.service.snapshot(io).running);
    harness.relay.set_refusing(true);
    try harness.relay.break_association(io, 0);
    const lost = try wait_snapshot(harness.service, io, 1, false);
    try std.testing.expectEqual(error.ProxyUdpAssociateFailed, lost.last_failure.?);
    try std.testing.expectEqual(association_state.State.retrying, lost.association.state);
    const workspace = try std.testing.allocator.create(utp.Workspace);
    defer std.testing.allocator.destroy(workspace);
    try std.testing.expectError(error.ProxyUdpAssociateFailed, dial(io, relayed, .{
        .address = .{ .ip4 = .loopback(9) },
        .timeout_ms = 500,
        .finish_us = test_now_us(io) + 500_000,
    }, workspace));
    _ = try wait_snapshot(harness.service, io, 2, false);
    try std.testing.expect(harness.relay.counters.refused.load(.acquire) >= 1);
    harness.relay.set_refusing(false);
    const reopened = try wait_snapshot(harness.service, io, 0, true);
    try std.testing.expectEqual(@as(u64, 2), reopened.opened);
    try std.testing.expect(harness.service.shared(io).? == relayed);
}

test "swarm uTP relay: relayed dials need both the relay route and a multiplexer" {
    const swarm = @import("swarm.zig");
    const config = test_config(.{ .ip4 = .loopback(1080) });
    var multiplexer: mux.Multiplexer = undefined;
    try swarm.require_utp_dial(config, &multiplexer);
    try std.testing.expectError(error.SourceRouteDenied, swarm.require_utp_dial(config, null));
    var tunnel_only = config;
    tunnel_only.policy.udp_associate = false;
    try std.testing.expectError(
        error.SourceRouteDenied,
        swarm.require_utp_dial(tunnel_only, &multiplexer),
    );
    try swarm.require_utp_dial(null, null);
}

test "swarm uTP relay: a dial after a lost association re-associates on demand" {
    const harness = try Harness.init(.{});
    defer harness.deinit();
    const io = harness.runtime.io();
    const allocator = std.testing.allocator;
    const config = test_config(harness.relay.address());
    const relayed = try harness.service.acquire(io, .{ .config = config });
    try harness.relay.break_association(io, 0);
    _ = try wait_snapshot(harness.service, io, 1, false);
    const server_mux = try allocator.create(mux.Multiplexer);
    defer allocator.destroy(server_mux);
    in_place.assign_defaults(mux.Multiplexer, server_mux);
    try server_mux.start(io, .{ .address = .{ .ip4 = .loopback(0) } });
    defer server_mux.stop(io) catch {};
    const workspaces = try allocator.alloc(utp.Workspace, 2);
    defer allocator.free(workspaces);
    const peer = try allocator.create(EchoPeer);
    defer allocator.destroy(peer);
    peer.* = .{ .multiplexer = server_mux, .workspace = &workspaces[0] };
    var serving = try io.concurrent(EchoPeer.run, .{ peer, io });
    defer serving.cancel(io) catch {};
    var stream = try dial(io, relayed, .{
        .address = try server_mux.address(io),
        .timeout_ms = 5000,
        .finish_us = test_now_us(io) + 5_000_000,
    }, &workspaces[1]);
    defer stream.deinit();
    var payload: [transfer_bytes]u8 = @splat(7);
    var echo: [transfer_bytes]u8 = undefined;
    try stream.write_all(&payload);
    try stream.read_all(&echo);
    try std.testing.expectEqualSlices(u8, &payload, &echo);
    try stream.write_all("!");
    try serving.await(io);
    try std.testing.expectEqual(@as(u64, 2), harness.service.snapshot(io).opened);
}
