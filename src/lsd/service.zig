const std = @import("std");
const lazy_memory = @import("../io/lazy_memory.zig");
const builtin = @import("builtin");
const Io = std.Io;
const posix = std.posix;
const wire = @import("message.zig");
const transport = @import("socket.zig");
const policy = @import("policy.zig");

pub const announce_check_interval_ms: i64 = 250;
pub const Phase = enum { stopped, running, disabled, failed };
pub const Status = struct {
    phase: Phase = .stopped,
    interfaces_active: u8 = 0,
    received_packets: u64 = 0,
    malformed_packets: u64 = 0,
    sent_packets: u64 = 0,
    failed_sends: u64 = 0,
    delivered_contacts: u64 = 0,
    dropped_contacts: u64 = 0,
    poll_cycles: u64 = 0,
    failure: ?anyerror = null,
    last_send_error: ?anyerror = null,
    last_peer_error: ?anyerror = null,
};
pub const Config = struct {
    networks: []const policy.Network = &.{},
    access: policy.Access = .{},
};
pub const Feed = struct {
    port: u16 = 0,
    listen_address: ?Io.net.IpAddress = null,
    privacy: policy.Privacy = .unknown,
    active: bool = true,
    hashes: [policy.hashes_per_transfer_max][20]u8 = undefined,
    hashes_len: u8 = 0,
};
pub const Subscription = struct {
    handle: u32,
    context: *anyopaque,
    read: *const fn (*anyopaque) Feed,
    peer: *const fn (*anyopaque, Io, Io.net.IpAddress) anyerror!void,
};

pub const Memory = struct {
    records: []policy.Record = &.{},
    subscriptions: []?Subscription = &.{},
    contacts: []policy.Contact = &.{},

    pub fn init(allocator: std.mem.Allocator, transfers: usize) !Memory {
        if (transfers == 0 or transfers > policy.transfers_capacity_max)
            return error.InvalidLsdCapacity;
        var result: Memory = .{};
        errdefer result.deinit(allocator);
        result.records = try lazy_memory.alloc(allocator, policy.Record, transfers);
        result.subscriptions = try lazy_memory.alloc(allocator, ?Subscription, transfers);
        result.contacts = try lazy_memory.alloc(allocator, policy.Contact, transfers);
        return result;
    }

    pub fn deinit(self: *Memory, allocator: std.mem.Allocator) void {
        if (self.records.len != 0) lazy_memory.free(allocator, self.records);
        if (self.subscriptions.len != 0) lazy_memory.free(allocator, self.subscriptions);
        if (self.contacts.len != 0) lazy_memory.free(allocator, self.contacts);
        self.* = .{};
    }

    pub fn bytes_required(transfers: usize) usize {
        return transfers * (@sizeOf(policy.Record) + @sizeOf(?Subscription) +
            @sizeOf(policy.Contact));
    }
};

pub const Service = struct {
    initialized: bool = false,
    mutex: Io.Mutex = .init,
    registry: policy.Registry = .{},
    inline_subscriptions: [policy.transfers_max]?Subscription = @splat(null),
    inline_contacts: [policy.transfers_max]policy.Contact = undefined,
    memory: Memory = .{},
    subscriptions_used: usize = 0,
    networks: [policy.interfaces_max]policy.Network = undefined,
    networks_len: u8 = 0,
    sockets: [policy.interfaces_max]transport.Socket = undefined,
    opened: u8 = 0,
    future: ?Io.Future(void) = null,
    status: Status = .{},
    received: [wire.bytes_max + 1]u8 = undefined,
    decoded_hashes: [wire.hashes_max][20]u8 = undefined,

    pub fn init(self: *Service, io: Io) !void {
        if (self.initialized) return error.LsdAlreadyInitialized;
        try io.checkCancel();
        const memory = self.memory;
        self.* = .{};
        var random: [16]u8 = undefined;
        io.random(&random);
        const cookie = std.fmt.bytesToHex(random, .lower);
        self.registry = try policy.Registry.init(&cookie);
        self.attach(memory);
        self.initialized = true;
    }

    pub fn attach(self: *Service, memory: Memory) void {
        std.debug.assert(memory.records.len == memory.subscriptions.len);
        std.debug.assert(memory.records.len == memory.contacts.len);
        self.memory = memory;
        self.subscriptions_used = 0;
        self.registry.attach(memory.records);
    }

    pub fn subscriptions(self: *Service) []?Subscription {
        return self.subscription_slots()[0..self.subscriptions_used];
    }

    fn subscription_slots(self: *Service) []?Subscription {
        if (self.memory.subscriptions.len != 0) return self.memory.subscriptions;
        return &self.inline_subscriptions;
    }

    fn contacts_scratch(self: *Service) []policy.Contact {
        if (self.memory.contacts.len != 0) return self.memory.contacts;
        return &self.inline_contacts;
    }

    pub fn deinit(self: *Service, io: Io) void {
        if (!self.initialized) return;
        _ = self.stop(io) catch {};
        for (self.subscriptions()) |*subscription| subscription.* = null;
        self.subscriptions_used = 0;
        self.initialized = false;
    }

    pub fn start(self: *Service, io: Io, config: Config) !Status {
        if (!self.initialized) return error.LsdNotInitialized;
        if (self.future != null) return error.LsdAlreadyRunning;
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        if (!config.access.allowed()) {
            self.registry.access = config.access;
            self.status = .{ .phase = .disabled };
            return self.status;
        }
        const configured_len = self.networks_len;
        try self.configure_networks(config.networks);
        self.registry.access = config.access;
        self.status = .{};
        self.open_and_launch(io) catch |err| {
            self.close_sockets(io);
            self.status.phase = .failed;
            self.status.failure = err;
            self.networks_len = configured_len;
            return err;
        };
        return self.status;
    }

    fn open_and_launch(self: *Service, io: Io) !void {
        for (self.networks[0..self.networks_len]) |network| {
            self.sockets[self.opened] = try transport.Socket.open(io, .{
                .interface = network.address,
            });
            self.opened += 1;
        }
        self.future = try io.concurrent(run, .{ self, io });
        self.status.phase = .running;
        self.status.interfaces_active = self.opened;
    }

    pub fn stop(self: *Service, io: Io) !Status {
        if (!self.initialized) return error.LsdNotInitialized;
        if (self.future) |*future| future.cancel(io);
        self.future = null;
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.status.phase != .failed) self.status.phase = .stopped;
        return self.status;
    }

    pub fn snapshot(self: *Service, io: Io) Status {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return self.status;
    }

    pub fn set_access(self: *Service, io: Io, access: policy.Access) !void {
        if (!self.initialized) return error.LsdNotInitialized;
        try self.mutex.lock(io);
        self.registry.access = access;
        self.mutex.unlock(io);
        if (!access.allowed()) {
            _ = try self.stop(io);
            self.mutex.lockUncancelable(io);
            self.status.phase = .disabled;
            self.status.failure = null;
            self.mutex.unlock(io);
        }
    }

    pub fn set_announce_interval(self: *Service, io: Io, interval_ms: u64) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.registry.interval_ms = interval_ms;
    }

    pub fn subscribe(self: *Service, io: Io, subscription: Subscription) !void {
        if (!self.initialized) return error.LsdNotInitialized;
        if (subscription.handle == 0) return error.InvalidHandle;
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        var found: ?usize = null;
        var free: ?usize = null;
        for (self.subscriptions(), 0..) |current, index| {
            if (current) |value| {
                if (value.handle == subscription.handle) found = index;
            } else if (free == null) free = index;
        }
        const capacity = self.subscription_slots().len;
        const extended = found == null and free == null and self.subscriptions_used < capacity;
        const index = found orelse free orelse
            if (extended) self.subscriptions_used else return error.TooManyLsdTransfers;
        try self.refresh(subscription);
        if (extended) self.subscriptions_used += 1;
        self.subscriptions()[index] = subscription;
    }

    pub fn unsubscribe(self: *Service, io: Io, handle: u32) bool {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        for (self.subscriptions()) |*subscription| {
            if (subscription.*) |value| {
                if (value.handle != handle) continue;
                subscription.* = null;
                return self.registry.remove(handle);
            }
        }
        return false;
    }

    fn configure_networks(self: *Service, networks: []const policy.Network) !void {
        if (networks.len == 0 or networks.len > policy.interfaces_max)
            return error.InvalidLsdInterface;
        for (networks, 0..) |network, index| {
            try network.validate();
            if (network.address.getPort() != 0) return error.InvalidLsdNetwork;
            for (networks[0..index]) |previous| {
                if (policy.same_address(network.address, previous.address))
                    return error.DuplicateLsdInterface;
            }
        }
        if (self.networks_len != 0) {
            if (networks.len != self.networks_len) return error.LsdInterfaceConfigurationChanged;
            for (networks, self.networks[0..self.networks_len]) |next, previous| {
                const same_address = policy.same_address(next.address, previous.address);
                if (!same_address or next.prefix_bits != previous.prefix_bits)
                    return error.LsdInterfaceConfigurationChanged;
            }
            return;
        }
        @memcpy(self.networks[0..networks.len], networks);
        self.networks_len = @intCast(networks.len);
    }

    fn refresh(self: *Service, subscription: Subscription) !void {
        const feed = subscription.read(subscription.context);
        if (feed.hashes_len > feed.hashes.len) return error.InvalidLsdFeed;
        try self.registry.update(.{
            .handle = subscription.handle,
            .port = feed.port,
            .privacy = feed.privacy,
            .active = feed.active,
            .listen_address = feed.listen_address,
            .hashes = feed.hashes[0..feed.hashes_len],
        });
    }

    fn run(self: *Service, io: Io) void {
        const failure: ?anyerror = result: {
            self.loop(io) catch |err| break :result if (err == error.Canceled) null else err;
            break :result null;
        };
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.close_sockets(io);
        self.status.failure = failure;
        self.status.phase = if (failure == null) .stopped else .failed;
    }

    fn close_sockets(self: *Service, io: Io) void {
        for (self.sockets[0..self.opened]) |*socket| socket.close(io);
        self.opened = 0;
        self.status.interfaces_active = 0;
    }

    fn loop(self: *Service, io: Io) !void {
        var next_check_ms: i64 = 0;
        while (true) {
            try io.checkCancel();
            const now_ms = Io.Clock.awake.now(io).toMilliseconds();
            if (now_ms >= next_check_ms) {
                try self.announce(io);
                next_check_ms = now_ms +| announce_check_interval_ms;
            }
            var ready: [policy.interfaces_max]bool = @splat(false);
            try self.poll(&ready, poll_timeout_ms(now_ms, next_check_ms));
            for (ready[0..self.opened], 0..) |available, index| {
                if (available) try self.receive(io, index);
            }
        }
    }

    fn announce(self: *Service, io: Io) !void {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        try increment(&self.status.poll_cycles);
        for (self.subscriptions()) |subscription| if (subscription) |value| try self.refresh(value);
        const milliseconds = Io.Clock.awake.now(io).toMilliseconds();
        if (milliseconds < 0) return error.LsdClockWentBack;
        for (self.sockets[0..self.opened], 0..) |*socket, index| {
            var hashes: [wire.hashes_max][20]u8 = undefined;
            const value = try self.registry.next(.{
                .interface_index = @intCast(index),
                .now_ms = @intCast(milliseconds),
                .network = self.networks[index],
            }, &hashes) orelse continue;
            var bytes: [wire.bytes_max]u8 = undefined;
            const encoded = try wire.encode(.{
                .family = if (self.networks[index].address == .ip4) .ip4 else .ip6,
                .port = value.port,
                .info_hashes = value.hashes,
                .cookie = self.registry.cookie[0..self.registry.cookie_len],
            }, &bytes);
            socket.send(io, encoded, timeout_ms(20)) catch |err| {
                if (err == error.Canceled) return err;
                try increment(&self.status.failed_sends);
                self.status.last_send_error = err;
                continue;
            };
            try increment(&self.status.sent_packets);
        }
    }

    fn poll(self: *const Service, ready: *[policy.interfaces_max]bool, wait_ms: i32) !void {
        if (comptime builtin.os.tag == .macos or builtin.os.tag == .linux)
            return self.poll_native(ready, wait_ms);
        return error.LsdMulticastUnsupported;
    }

    fn poll_native(
        self: *const Service,
        ready: *[policy.interfaces_max]bool,
        wait_ms: i32,
    ) !void {
        var descriptors: [policy.interfaces_max]posix.pollfd = undefined;
        for (self.sockets[0..self.opened], 0..) |socket, index|
            descriptors[index] = .{
                .fd = socket.socket.handle,
                .events = posix.POLL.IN,
                .revents = 0,
            };
        const rc = posix.system.poll(&descriptors, self.opened, wait_ms);
        switch (posix.errno(rc)) {
            .SUCCESS => {},
            .INTR => return,
            .NOMEM => return error.SystemResources,
            else => return error.Unexpected,
        }
        for (descriptors[0..self.opened], 0..) |descriptor, index| {
            if (descriptor.revents & (posix.POLL.ERR | posix.POLL.HUP | posix.POLL.NVAL) != 0)
                return error.LsdSocketClosed;
            ready[index] = descriptor.revents & posix.POLL.IN != 0;
        }
    }

    fn receive(self: *Service, io: Io, index: usize) !void {
        const packet = self.sockets[index].receive(io, &self.received, timeout_ms(1)) catch |err| {
            if (err == error.Timeout) return;
            if (err != error.LsdPacketTooLarge) return err;
            try self.mutex.lock(io);
            defer self.mutex.unlock(io);
            try increment(&self.status.received_packets);
            try increment(&self.status.malformed_packets);
            return;
        };
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        try increment(&self.status.received_packets);
        const announce_value = wire.decode(packet.data, &self.decoded_hashes) catch {
            try increment(&self.status.malformed_packets);
            return;
        };
        const found = try self.registry.contacts(.{
            .network = self.networks[index],
            .source = packet.from,
            .announce = announce_value,
        }, self.contacts_scratch());
        for (found) |contact| try self.deliver(io, contact);
    }

    fn deliver(self: *Service, io: Io, contact: policy.Contact) !void {
        for (self.subscriptions()) |subscription| {
            const value = subscription orelse continue;
            if (value.handle != contact.handle) continue;
            value.peer(value.context, io, contact.address) catch |err| {
                if (err == error.Canceled) return err;
                try increment(&self.status.dropped_contacts);
                self.status.last_peer_error = err;
                return;
            };
            try increment(&self.status.delivered_contacts);
            return;
        }
        return error.InvalidLsdSubscription;
    }
};

fn poll_timeout_ms(now_ms: i64, next_check_ms: i64) i32 {
    return @intCast(std.math.clamp(next_check_ms -| now_ms, 0, announce_check_interval_ms));
}

test "LSD service: the worker sleeps until the next announce check instead of spinning" {
    try std.testing.expectEqual(@as(i32, 250), poll_timeout_ms(1000, 1250));
    try std.testing.expectEqual(@as(i32, 1), poll_timeout_ms(1249, 1250));
    try std.testing.expectEqual(@as(i32, 0), poll_timeout_ms(1300, 1250));
    try std.testing.expectEqual(@as(i32, 250), poll_timeout_ms(0, std.math.maxInt(i64)));
}

fn increment(value: *u64) !void {
    value.* = std.math.add(u64, value.*, 1) catch return error.CounterExhausted;
}

fn timeout_ms(milliseconds: u32) Io.Timeout {
    return .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(milliseconds) } };
}

const Inbox = @import("../session/peer_inbox.zig").Inbox;
const TestSink = struct {
    inbox_records: @import("../session/peer_inbox.zig").Records = undefined,
    inbox: Inbox = .{},
    reads: std.atomic.Value(u32) = .init(0),
    privacy: std.atomic.Value(u8) = .init(@backingInt(policy.Privacy.public)),
    failed_peer: std.atomic.Value(bool) = .init(false),

    fn subscription(self: *TestSink, handle: u32) Subscription {
        self.inbox.bind(&self.inbox_records);
        return .{ .handle = handle, .context = self, .read = read, .peer = peer };
    }

    fn read(context: *anyopaque) Feed {
        const self: *TestSink = @ptrCast(@alignCast(context));
        _ = self.reads.fetchAdd(1, .monotonic);
        const privacy: policy.Privacy = switch (self.privacy.load(.acquire)) {
            @backingInt(policy.Privacy.public) => .public,
            @backingInt(policy.Privacy.private) => .private,
            else => .unknown,
        };
        return .{
            .port = 50001,
            .privacy = privacy,
            .hashes = @splat(@splat(1)),
            .hashes_len = 1,
        };
    }

    fn peer(context: *anyopaque, io: Io, address: Io.net.IpAddress) !void {
        const self: *TestSink = @ptrCast(@alignCast(context));
        if (self.failed_peer.load(.acquire)) return error.TooManyPeers;
        try self.inbox.push(io, address);
    }
};

const TestHarness = struct {
    runtime: *@import("../io/runtime.zig").Runtime,
    service: *Service,

    fn init() !TestHarness {
        const runtime = try std.testing.allocator.create(@import("../io/runtime.zig").Runtime);
        errdefer std.testing.allocator.destroy(runtime);
        try runtime.init();
        errdefer runtime.deinit();
        const service = try std.testing.allocator.create(Service);
        errdefer std.testing.allocator.destroy(service);
        service.* = .{};
        try service.init(runtime.io());
        return .{ .runtime = runtime, .service = service };
    }

    fn deinit(self: TestHarness) void {
        self.service.deinit(self.runtime.io());
        std.testing.allocator.destroy(self.service);
        self.runtime.deinit();
        std.testing.allocator.destroy(self.runtime);
    }
};

const loopback_networks: [1]policy.Network = .{
    .{ .address = .{ .ip4 = .loopback(0) }, .prefix_bits = 8 },
};

fn loopback_config() Config {
    return .{ .networks = &loopback_networks };
}

fn wait_status(
    service: *Service,
    io: Io,
    field: enum { received, delivered, dropped },
    min: u64,
) !Status {
    for (0..1000) |_| {
        const status = service.snapshot(io);
        if (status.phase == .failed) return status.failure orelse error.LsdServiceFailed;
        const count = switch (field) {
            .received => status.received_packets,
            .delivered => status.delivered_contacts,
            .dropped => status.dropped_contacts,
        };
        if (count >= min) return status;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    return error.LsdServiceDeadline;
}

fn send_test_peer(peer: *transport.Socket, io: Io) !void {
    var bytes: [wire.bytes_max]u8 = undefined;
    const encoded = try wire.encode(.{
        .family = .ip4,
        .port = 50002,
        .info_hashes = &.{@splat(1)},
        .cookie = "external-test-peer",
    }, &bytes);
    try peer.send(io, encoded, timeout_ms(1000));
}

fn read_test_announcement(peer: *transport.Socket, io: Io) !void {
    var bytes: [wire.bytes_max + 1]u8 = undefined;
    var hashes: [wire.hashes_max][20]u8 = undefined;
    const timeout: Io.Timeout = .{ .deadline = timeout_ms(1000).toTimestamp(io).? };
    for (0..32) |_| {
        const packet = try peer.receive(io, &bytes, timeout);
        const announce_value = wire.decode(packet.data, &hashes) catch continue;
        if (announce_value.port != 50001 or announce_value.info_hashes.len != 1) continue;
        if (!std.mem.allEqual(u8, &announce_value.info_hashes[0], 1)) continue;
        try std.testing.expect(announce_value.cookie != null);
        return;
    }
    return error.LsdAnnouncementMissing;
}

test "LSD service: multicast reaches peer inbox and unsubscribe retires the borrowed context" {
    if (!transport.multicast_supported) return error.SkipZigTest;
    const harness = try TestHarness.init();
    defer harness.deinit();
    const io = harness.runtime.io();
    const service = harness.service;
    var sink: TestSink = .{};
    try service.subscribe(io, sink.subscription(7));
    var peer = try transport.Socket.open(io, .{ .interface = .{ .ip4 = .loopback(0) } });
    defer peer.close(io);
    try std.testing.expect((try service.start(io, loopback_config())).phase == .running);
    try read_test_announcement(&peer, io);
    try send_test_peer(&peer, io);
    _ = try wait_status(service, io, .delivered, 1);
    var revision: u64 = 0;
    const contact = (try sink.inbox.next_since(io, &revision)).?;
    try std.testing.expectEqual(@as(u16, 50002), contact.getPort());
    try std.testing.expectEqualSlices(u8, &.{ 127, 0, 0, 1 }, &contact.ip4.bytes);
    try std.testing.expect(service.unsubscribe(io, 7));
    const reads = sink.reads.load(.acquire);
    const received = service.snapshot(io).received_packets;
    try send_test_peer(&peer, io);
    _ = try wait_status(service, io, .received, received + 1);
    try std.testing.expectEqual(reads, sink.reads.load(.acquire));
    try std.testing.expectEqual(@as(u64, 1), try sink.inbox.current_revision(io));
    const stopped = try service.stop(io);
    try std.testing.expect(stopped.phase == .stopped);
    try std.testing.expectEqual(@as(u8, 0), stopped.interfaces_active);
    try harness.runtime.quiesce();
    try std.testing.expectEqual(@as(u32, 0), harness.runtime.pool.snapshot().used);
    try std.testing.expectEqual(@as(usize, 0), harness.runtime.pool.snapshot().denied);
}

test "LSD service: private publication stays suppressed and metadata changes are refreshed" {
    if (!transport.multicast_supported) return error.SkipZigTest;
    const harness = try TestHarness.init();
    defer harness.deinit();
    const io = harness.runtime.io();
    const service = harness.service;
    var sink: TestSink = .{};
    sink.privacy.store(@backingInt(policy.Privacy.private), .release);
    try service.subscribe(io, sink.subscription(7));
    var peer = try transport.Socket.open(io, .{ .interface = .{ .ip4 = .loopback(0) } });
    defer peer.close(io);
    _ = try service.start(io, loopback_config());
    try send_test_peer(&peer, io);
    const private = try wait_status(service, io, .received, 1);
    try std.testing.expectEqual(@as(u64, 0), private.sent_packets);
    try std.testing.expectEqual(@as(u64, 0), private.delivered_contacts);
    sink.privacy.store(@backingInt(policy.Privacy.public), .release);
    try read_test_announcement(&peer, io);
    sink.failed_peer.store(true, .release);
    try send_test_peer(&peer, io);
    const dropped = try wait_status(service, io, .dropped, 1);
    try std.testing.expect(dropped.phase == .running);
    try std.testing.expectEqual(error.TooManyPeers, dropped.last_peer_error.?);
}

test "LSD service: disabled admission opens no sockets and invalid configuration is transactional" {
    const harness = try TestHarness.init();
    defer harness.deinit();
    const io = harness.runtime.io();
    const service = harness.service;
    const disabled = try service.start(io, .{ .networks = &.{}, .access = .{ .enabled = false } });
    try std.testing.expect(disabled.phase == .disabled);
    try std.testing.expect(service.future == null);
    try std.testing.expectEqual(@as(u8, 0), service.opened);
    var invalid = loopback_config().networks[0];
    invalid.prefix_bits = 0;
    try std.testing.expectError(error.InvalidLsdNetwork, service.start(io, .{
        .networks = &.{invalid},
    }));
    try std.testing.expectEqual(@as(u8, 0), service.networks_len);
    try std.testing.expectError(error.DuplicateLsdInterface, service.start(io, .{
        .networks = &.{ loopback_config().networks[0], loopback_config().networks[0] },
    }));
    try std.testing.expectEqual(@as(u8, 0), service.networks_len);
}

test "LSD service: failed partial startup closes sockets and permits corrected interfaces" {
    if (!transport.multicast_supported) return error.SkipZigTest;
    const harness = try TestHarness.init();
    defer harness.deinit();
    const io = harness.runtime.io();
    const service = harness.service;
    const invalid: policy.Network = .{
        .address = .{ .ip4 = .{ .bytes = .{ 192, 0, 2, 123 }, .port = 0 } },
        .prefix_bits = 24,
    };
    if (service.start(io, .{ .networks = &.{ loopback_networks[0], invalid } })) |_| {
        return error.UnexpectedLsdInterfaceAccepted;
    } else |err| {
        if (err != error.AddressUnavailable and err != error.InterfaceNotFound) return err;
        try std.testing.expectEqual(err, service.snapshot(io).failure.?);
    }
    try std.testing.expect(service.snapshot(io).phase == .failed);
    try std.testing.expectEqual(@as(u8, 0), service.opened);
    try std.testing.expectEqual(@as(u8, 0), service.networks_len);
    try std.testing.expect(service.future == null);
    const corrected = try service.start(io, loopback_config());
    try std.testing.expect(corrected.phase == .running);
    try std.testing.expectEqual(@as(u8, 1), corrected.interfaces_active);
    try std.testing.expect(corrected.failure == null);
}

test "LSD service: disabling for proxy retires the worker and closes memberships" {
    if (!transport.multicast_supported) return error.SkipZigTest;
    const harness = try TestHarness.init();
    defer harness.deinit();
    const io = harness.runtime.io();
    const service = harness.service;
    _ = try service.start(io, loopback_config());
    try std.testing.expectError(error.LsdAlreadyRunning, service.start(io, loopback_config()));
    try std.testing.expectError(error.LsdAlreadyInitialized, service.init(io));
    try service.set_access(io, .{ .proxy_active = true });
    const disabled = service.snapshot(io);
    try std.testing.expect(disabled.phase == .disabled);
    try std.testing.expectEqual(@as(u8, 0), disabled.interfaces_active);
    try std.testing.expect(service.future == null);
    try harness.runtime.quiesce();
    try std.testing.expectEqual(@as(u32, 0), harness.runtime.pool.snapshot().used);
}

test "LSD service: restart preserves announcement pacing and interface identity" {
    if (!transport.multicast_supported) return error.SkipZigTest;
    const harness = try TestHarness.init();
    defer harness.deinit();
    const io = harness.runtime.io();
    const service = harness.service;
    var sink: TestSink = .{};
    try service.subscribe(io, sink.subscription(7));
    var peer = try transport.Socket.open(io, .{ .interface = .{ .ip4 = .loopback(0) } });
    defer peer.close(io);
    _ = try service.start(io, loopback_config());
    try read_test_announcement(&peer, io);
    _ = try service.stop(io);
    var changed = loopback_networks;
    changed[0].prefix_bits = 7;
    try std.testing.expectError(error.LsdInterfaceConfigurationChanged, service.start(io, .{
        .networks = &changed,
    }));
    _ = try service.start(io, loopback_config());
    try send_test_peer(&peer, io);
    const observed = try wait_status(service, io, .delivered, 1);
    try std.testing.expectEqual(@as(u64, 0), observed.sent_packets);
}

const TestWorkerGate = struct {
    ready: Io.Event = .unset,
    release: Io.Event = .unset,
    count: std.atomic.Value(u32) = .init(0),

    fn run(self: *TestWorkerGate, io: Io) void {
        if (self.count.fetchAdd(1, .acq_rel) + 1 == @import("../io/runtime.zig").workers_max)
            self.ready.set(io);
        self.release.wait(io) catch {};
    }
};

test "LSD service: worker saturation closes every startup socket without growing the pool" {
    if (!transport.multicast_supported) return error.SkipZigTest;
    const harness = try TestHarness.init();
    defer harness.deinit();
    const io = harness.runtime.io();
    var gate: TestWorkerGate = .{};
    var group: Io.Group = .init;
    defer group.cancel(io);
    for (0..@import("../io/runtime.zig").tasks_max) |_|
        try group.concurrent(io, TestWorkerGate.run, .{ &gate, io });
    try gate.ready.wait(io);
    try std.testing.expectError(
        error.ConcurrencyUnavailable,
        harness.service.start(io, loopback_config()),
    );
    try std.testing.expectEqual(@as(u8, 0), harness.service.opened);
    try std.testing.expectEqual(@as(u8, 0), harness.service.networks_len);
    try std.testing.expect(harness.service.future == null);
    gate.release.set(io);
    try group.await(io);
    try harness.runtime.quiesce();
    _ = try harness.service.start(io, loopback_config());
    _ = try harness.service.stop(io);
    try harness.runtime.quiesce();
    try std.testing.expectEqual(@as(u32, 0), harness.runtime.pool.snapshot().used);
    try std.testing.expectEqual(@as(usize, 0), harness.runtime.pool.snapshot().denied);
}

test "LSD service: interface identity includes IPv6 scope during admission and restart" {
    var service: Service = .{};
    var networks: [2]policy.Network = .{
        .{ .address = .{ .ip6 = .loopback(0) }, .prefix_bits = 128 },
        .{ .address = .{ .ip6 = .loopback(0) }, .prefix_bits = 128 },
    };
    networks[0].address.ip6.interface.index = 1;
    networks[1].address.ip6.interface.index = 2;
    try service.configure_networks(&networks);
    try std.testing.expectEqual(@as(u8, 2), service.networks_len);
    try service.configure_networks(&networks);
    networks[1].address.ip6.interface.index = 3;
    try std.testing.expectError(
        error.LsdInterfaceConfigurationChanged,
        service.configure_networks(&networks),
    );
    networks[1].address.ip6.interface.index = 1;
    try std.testing.expectError(error.DuplicateLsdInterface, service.configure_networks(&networks));
}
