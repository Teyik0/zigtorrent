const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const proxy = @import("../net/proxy/root.zig");
const udp_relay = @import("../net/proxy/udp_relay.zig");
const association_state = @import("../net/proxy/association_state.zig");

pub const association_timeout_ms_default: u32 = 10_000;
pub const backoff_ms_min: u32 = 250;
pub const backoff_ms_max: u32 = 30_000;

pub const Snapshot = struct {
    running: bool = false,
    maintained: bool = false,
    relay_address: ?Io.net.IpAddress = null,
    opened: u64 = 0,
    failed: u64 = 0,
    last_failure: ?anyerror = null,
    association: association_state.Status = .{},
};

pub const Start = struct {
    config: proxy.Config,
    timeout_ms: u32 = association_timeout_ms_default,
};

pub const Service = struct {
    mutex: Io.Mutex = .init,
    route: udp_relay.Route = .{},
    association: ?udp_relay.Association = null,
    options: ?Start = null,
    maintainer: ?Io.Future(Io.Cancelable!void) = null,
    opened: u64 = 0,
    failed: u64 = 0,
    last_failure: ?anyerror = null,
    last_error: ?anyerror = null,

    pub fn start(self: *Service, io: Io, options: Start) !udp_relay.Relay {
        if (!proxy.exposure(options.config).relayed_dht) return error.ProxyExposureDenied;
        if (options.timeout_ms == 0) return error.InvalidTimeout;
        self.stop(io);
        self.mutex.lockUncancelable(io);
        self.options = options;
        self.mutex.unlock(io);
        _ = self.reopen(io) catch |err| {
            self.stop(io);
            return err;
        };
        self.maintainer = io.concurrent(maintain, .{ self, io }) catch |err| {
            self.stop(io);
            return err;
        };
        return self.route.load(io) orelse .{ .address = options.config.address };
    }

    pub fn relay_route(self: *Service) *udp_relay.Route {
        return &self.route;
    }

    pub fn active(self: *Service, io: Io) bool {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return self.options != null;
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
        self.options = null;
    }

    pub fn snapshot(self: *Service, io: Io) Snapshot {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return .{
            .running = self.association != null,
            .maintained = self.options != null,
            .relay_address = if (self.association) |value| value.relay.address else null,
            .opened = self.opened,
            .failed = self.failed,
            .last_failure = self.last_failure,
            .association = association_state.status(.{
                .maintained = self.options != null,
                .associated = self.association != null,
                .retries = self.failed,
                .last_error = self.last_error,
            }),
        };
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
            if (!try self.reopen(io)) retry_ms = @min(retry_ms *| 2, backoff_ms_max);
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
        self.note_failure_locked(error.AssociationClosed);
        self.close_locked(io);
    }

    fn reopen(self: *Service, io: Io) Io.Cancelable!bool {
        self.mutex.lockUncancelable(io);
        const pending = self.options;
        self.mutex.unlock(io);
        const options = pending orelse return false;
        const result = associate(io, options);
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        var association = result catch |err| {
            if (err == error.Canceled) return error.Canceled;
            self.note_failure_locked(err);
            return false;
        };
        if (self.options == null or self.association != null) {
            association.close(io);
            return self.association != null;
        }
        self.association = association;
        self.route.store(io, association.relay);
        self.opened +|= 1;
        self.last_failure = null;
        return true;
    }

    fn note_failure_locked(self: *Service, failure: anyerror) void {
        self.failed +|= 1;
        self.last_failure = error.ProxyUdpAssociateFailed;
        self.last_error = failure;
    }

    fn close_locked(self: *Service, io: Io) void {
        self.route.store(io, null);
        var association = self.association orelse return;
        association.close(io);
        self.association = null;
    }
};

fn associate(io: Io, options: Start) !udp_relay.Association {
    const timeout: Io.Timeout = .{ .duration = .{
        .clock = .awake,
        .raw = .fromMilliseconds(options.timeout_ms),
    } };
    var association = try udp_relay.Association.open(io, .{
        .config = options.config,
        .deadline = timeout.toTimestamp(io) orelse return error.InvalidTimeout,
    });
    const expected = std.meta.activeTag(options.config.address);
    if (std.meta.activeTag(association.relay.address) != expected) {
        association.close(io);
        return error.AddressFamilyUnsupported;
    }
    return association;
}

const udp_fixture = @import("../net/proxy/udp_fixture.zig");

fn test_config(address: Io.net.IpAddress) proxy.Config {
    return .{
        .address = address,
        .policy = .{ .kind = .socks5, .udp_associate = true, .discovery = true },
    };
}

fn wait_snapshot(service: *Service, io: Io, failed_min: u64, running: bool) !Snapshot {
    for (0..1000) |_| {
        const current = service.snapshot(io);
        if (current.failed >= failed_min and current.running == running) return current;
        try io.sleep(.fromMilliseconds(10), .awake);
    }
    return error.Timeout;
}

test "DHT relay: a refused association keeps the route closed and re-associates later" {
    const io = testing_io;
    var relay = try udp_fixture.Server.init(io, .{ .refuse_udp = true });
    defer relay.deinit(io);
    try relay.start(io);
    var service: Service = .{};
    defer service.stop(io);
    const placeholder = try service.start(io, .{ .config = test_config(relay.address()) });
    try std.testing.expect(placeholder.address.eql(&relay.address()));
    try std.testing.expect(service.relay_route().load(io) == null);
    const refused = try wait_snapshot(&service, io, 2, false);
    try std.testing.expect(refused.maintained);
    try std.testing.expectEqual(error.ProxyUdpAssociateFailed, refused.last_failure.?);
    try std.testing.expectEqual(association_state.State.retrying, refused.association.state);
    try std.testing.expect(refused.association.retries >= 2);
    try std.testing.expect(refused.association.last_error != null);
    relay.set_refusing(false);
    const reopened = try wait_snapshot(&service, io, 0, true);
    try std.testing.expectEqual(@as(u64, 1), reopened.opened);
    try std.testing.expectEqual(association_state.State.up, reopened.association.state);
    const routed = service.relay_route().load(io) orelse return error.TestUnexpectedResult;
    try std.testing.expect(routed.address.eql(&reopened.relay_address.?));
}

test "DHT relay: a lost association closes the route and is re-established with backoff" {
    const io = testing_io;
    var relay = try udp_fixture.Server.init(io, .{});
    defer relay.deinit(io);
    try relay.start(io);
    var service: Service = .{};
    defer service.stop(io);
    const first = try service.start(io, .{ .config = test_config(relay.address()) });
    try std.testing.expect(service.relay_route().load(io).?.address.eql(&first.address));
    relay.set_refusing(true);
    try relay.break_association(io, 0);
    _ = try wait_snapshot(&service, io, 2, false);
    try std.testing.expect(service.relay_route().load(io) == null);
    relay.set_refusing(false);
    const reopened = try wait_snapshot(&service, io, 0, true);
    try std.testing.expectEqual(@as(u64, 2), reopened.opened);
    try std.testing.expectEqual(@as(u32, 2), relay.counters.associations.load(.acquire));
    try std.testing.expect(reopened.association.last_error != null);
    service.stop(io);
    try std.testing.expect(!service.snapshot(io).maintained);
    const stopped = service.snapshot(io).association;
    try std.testing.expectEqual(association_state.State.none, stopped.state);
    try std.testing.expect(service.relay_route().load(io) == null);
}

const Stopper = struct {
    fn run(service: *Service, io: Io, stopped: *std.atomic.Value(bool)) void {
        service.stop(io);
        stopped.store(true, .release);
    }
};

test "DHT relay: stop cancels a re-association blocked on a silent proxy" {
    const io = testing_io;
    var reserved = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    const address = reserved.socket.address;
    reserved.deinit(io);
    var service: Service = .{};
    defer service.stop(io);
    _ = try service.start(io, .{ .config = test_config(address), .timeout_ms = 60_000 });
    try std.testing.expect(service.relay_route().load(io) == null);
    var silent = try address.listen(io, .{ .reuse_address = true });
    defer silent.deinit(io);
    const pending = try silent.accept(io);
    defer pending.close(io);
    try io.sleep(.fromMilliseconds(50), .awake);
    var stopped: std.atomic.Value(bool) = .init(false);
    var stopper = try io.concurrent(Stopper.run, .{ &service, io, &stopped });
    defer stopper.await(io);
    for (0..200) |_| {
        if (stopped.load(.acquire)) break;
        try io.sleep(.fromMilliseconds(10), .awake);
    }
    try std.testing.expect(stopped.load(.acquire));
    try std.testing.expect(!service.snapshot(io).maintained);
}

test "DHT relay: only a SOCKS5 UDP associate that admits DHT may start" {
    var service: Service = .{};
    var tunnel_only = test_config(.{ .ip4 = .loopback(1080) });
    tunnel_only.policy.udp_associate = false;
    try std.testing.expectError(
        error.ProxyExposureDenied,
        service.start(testing_io, .{ .config = tunnel_only }),
    );
}
