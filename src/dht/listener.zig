const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const server = @import("server.zig");
const state = @import("server_state.zig");
const cache_store = @import("routing_store.zig");
const message = @import("message.zig");
const query_driver = @import("query_driver.zig");
const item_lookup = @import("item_lookup.zig");
const scrape_lookup = @import("scrape_lookup.zig");
const sample_crawl = @import("sample_crawl.zig");
const bootstrap_module = @import("bootstrap.zig");
const cache_codec = @import("routing_cache.zig");
const torrents = @import("torrents.zig");
const settings_module = @import("settings.zig");

pub const Phase = state.Phase;
pub const Status = state.Status;
pub const Config = struct {
    address: Io.net.IpAddress,
    bootstrap: ?Io.net.IpAddress = null,
    public_bootstrap: ?@import("bootstrap.zig").Config = null,
    public_address: ?Io.net.IpAddress = null,
    read_only: bool = false,
    cache_directory: []const u8 = "",
    torrents: ?*torrents.Registry = null,
    routers: []const bootstrap_module.Router = &.{},
    resolver: ?Io.net.IpAddress = null,
    router_timeout_ms: u32 = 1000,
    saved_table: []const u8 = "",
    settings: settings_module.Settings = .{},
    address_filter: ?server.AddressFilter = null,
    relay: ?server.Relay = null,
    relay_route: ?*server.RelayRoute = null,
    shared: ?*server.SharedChannel = null,
};
pub const AddressFilter = server.AddressFilter;
pub const SharedChannel = server.SharedChannel;
pub const Relay = server.Relay;
pub const RelayRoute = server.RelayRoute;
pub const ClientRequest = struct {
    bootstrap: ?Io.net.IpAddress = null,
    timing: query_driver.Timing,
    transaction_seed: ?u32 = null,
};
pub const ItemGet = struct {
    client: ClientRequest,
    target: [20]u8,
    kind: item_lookup.Kind,
    salt: []const u8 = "",
    seq_min: ?i64 = null,
};
pub const ScrapeRequest = struct { client: ClientRequest, info_hash: [20]u8 };
pub const CrawlRequest = struct {
    client: ClientRequest,
    target: [20]u8,
    queries_max: u8 = sample_crawl.nodes_max,
};
const ClientIdentity = struct { node_id: [20]u8, seeds: query_driver.Seeds };
const ContactStorage = [state.contacts_max]message.Contact;

pub const Listener = struct {
    workspace: server.Workspace = undefined,
    cache: cache_store.Store = .{},
    control: state.Control = .{},
    options: server.Options = .{ .address = .{ .ip4 = .loopback(0) } },
    future: ?Io.Future(void) = null,
    failure: ?anyerror = null,
    routers: bootstrap_module.Routers = .{},
    saved_input: [cache_codec.bytes_max]u8 = undefined,

    pub fn start(self: *Listener, io: Io, config: Config) !Status {
        if (overlap(std.mem.asBytes(self), config.cache_directory)) return error.BufferOverlap;
        if (overlap(std.mem.asBytes(self), config.saved_table)) return error.BufferOverlap;
        try config.settings.validate();
        if (config.saved_table.len > self.saved_input.len) return error.DhtStateTooLarge;
        if (self.future != null) {
            const phase = self.control.snapshot(io).phase;
            if (phase != .failed and phase != .stopped) return error.DhtListenerAlreadyRunning;
            self.join(io);
        }
        if (config.relay) |relay| {
            if (std.meta.activeTag(relay.address) != std.meta.activeTag(config.address))
                return error.AddressFamilyUnsupported;
        }
        const routers = try bootstrap_module.Routers.init(.{
            .routers = config.routers,
            .resolver = if (config.relay == null) config.resolver else null,
            .timeout_ms = config.router_timeout_ms,
        });
        const saved = try self.load_saved(config.saved_table);
        in_place.assign_defaults(state.Control, &self.control);
        self.routers = routers;
        self.control.status = .{
            .phase = .starting,
            .cache_enabled = config.cache_directory.len != 0,
        };
        self.failure = null;
        if (config.cache_directory.len != 0) {
            self.cache.open(io, config.cache_directory) catch |err| {
                self.failure = err;
                self.control.finish(io, err);
                return err;
            };
        }
        errdefer self.close(io);
        self.options = .{
            .address = config.address,
            .timeout_ms = null,
            .bootstrap = config.bootstrap,
            .public_bootstrap = if (config.relay == null) config.public_bootstrap else null,
            .public_address = config.public_address,
            .read_only = config.read_only,
            .cache = if (config.cache_directory.len == 0) null else &self.cache,
            .control = &self.control,
            .torrents = config.torrents,
            .routers = if (routers.len == 0) null else &self.routers,
            .saved = saved,
            .settings = config.settings,
            .address_filter = config.address_filter,
            .relay = config.relay,
            .relay_route = config.relay_route,
            .shared = config.shared,
        };
        self.future = io.concurrent(run, .{ self, io }) catch |err| {
            self.failure = err;
            self.control.finish(io, err);
            return err;
        };
        try self.control.ready.wait(io);
        const result = self.control.snapshot(io);
        if (result.phase == .failed) {
            self.join(io);
            return self.failure orelse error.DhtListenerFailed;
        }
        return result;
    }

    pub fn snapshot(self: *Listener, io: Io) !Status {
        return self.control.snapshot(io);
    }

    pub fn set_external_address(self: *Listener, io: Io, address: Io.net.IpAddress) void {
        self.control.set_external(io, address);
    }

    pub fn save_table(self: *Listener, io: Io, output: []u8) ![]const u8 {
        return self.control.copy_table(io, output);
    }

    fn load_saved(self: *Listener, bytes: []const u8) !?cache_codec.Decoded {
        if (bytes.len == 0) return null;
        @memcpy(self.saved_input[0..bytes.len], bytes);
        return try cache_codec.decode(self.saved_input[0..bytes.len]);
    }

    pub fn get_item(
        self: *Listener,
        io: Io,
        request: ItemGet,
        workspace: *item_lookup.Workspace,
    ) !item_lookup.Item {
        var storage: ContactStorage = undefined;
        const client = try self.client_identity(io, request.client.bootstrap, &storage);
        return item_lookup.get(io, .{
            .node_id = client.node_id,
            .target = request.target,
            .kind = request.kind,
            .salt = request.salt,
            .seq_min = request.seq_min,
            .seeds = client.seeds,
            .timing = request.client.timing,
            .transaction_seed = request.client.transaction_seed,
        }, workspace);
    }

    pub fn put_item(
        self: *Listener,
        io: Io,
        options: item_lookup.PutOptions,
        workspace: *item_lookup.Workspace,
    ) !item_lookup.PutResult {
        var storage: ContactStorage = undefined;
        const client = try self.client_identity(io, null, &storage);
        if (!std.mem.eql(u8, &client.node_id, &workspace.node_id))
            return error.DhtItemLookupRequired;
        return item_lookup.put(io, options, workspace);
    }

    pub fn scrape(
        self: *Listener,
        io: Io,
        request: ScrapeRequest,
        workspace: *scrape_lookup.Workspace,
    ) !scrape_lookup.Estimate {
        var storage: ContactStorage = undefined;
        const client = try self.client_identity(io, request.client.bootstrap, &storage);
        return scrape_lookup.scrape(io, .{
            .node_id = client.node_id,
            .info_hash = request.info_hash,
            .seeds = client.seeds,
            .timing = request.client.timing,
            .transaction_seed = request.client.transaction_seed,
        }, workspace);
    }

    pub fn crawl_samples(
        self: *Listener,
        io: Io,
        request: CrawlRequest,
        workspace: *sample_crawl.Workspace,
    ) !sample_crawl.Crawl {
        var storage: ContactStorage = undefined;
        const client = try self.client_identity(io, request.client.bootstrap, &storage);
        return sample_crawl.crawl(io, .{
            .node_id = client.node_id,
            .target = request.target,
            .seeds = client.seeds,
            .timing = request.client.timing,
            .queries_max = request.queries_max,
            .transaction_seed = request.client.transaction_seed,
        }, workspace);
    }

    fn client_identity(
        self: *Listener,
        io: Io,
        bootstrap: ?Io.net.IpAddress,
        storage: *ContactStorage,
    ) !ClientIdentity {
        if (self.options.relay != null) return error.SourceRouteDenied;
        const status = self.control.snapshot(io);
        if (status.phase != .listening) return error.DhtListenerNotListening;
        const contacts = status.known_contacts();
        @memcpy(storage[0..contacts.len], contacts);
        const seeds: query_driver.Seeds = .{
            .bootstrap = bootstrap orelse self.options.bootstrap,
            .contacts = storage[0..contacts.len],
        };
        if (seeds.bootstrap == null and contacts.len == 0) return error.DhtBootstrapRequired;
        return .{ .node_id = status.node_id, .seeds = seeds };
    }

    pub fn stop(self: *Listener, io: Io) !Status {
        self.control.stop(io);
        self.join(io);
        if (self.failure) |err| return err;
        return self.control.snapshot(io);
    }

    pub fn close(self: *Listener, io: Io) void {
        _ = self.stop(io) catch {};
        self.cache.close(io);
    }

    fn join(self: *Listener, io: Io) void {
        if (self.future) |*future| future.await(io);
        self.future = null;
    }

    fn run(self: *Listener, io: Io) void {
        _ = server.serve(io, self.options, &self.workspace) catch |err| {
            self.failure = err;
        };
        self.cache.close(io);
        self.control.finish(io, self.failure);
    }
};

const Harness = struct {
    const Runtime = @import("../io/runtime.zig").Runtime;
    listener: *Listener,
    runtime: *Runtime,

    fn init() !Harness {
        const listener = try std.testing.allocator.create(Listener);
        errdefer std.testing.allocator.destroy(listener);
        in_place.assign_defaults(@TypeOf(listener.*), listener);
        const runtime = try std.testing.allocator.create(Runtime);
        errdefer std.testing.allocator.destroy(runtime);
        try runtime.init();
        return .{ .listener = listener, .runtime = runtime };
    }

    fn deinit(self: Harness) void {
        self.listener.close(self.runtime.io());
        self.runtime.deinit();
        std.testing.allocator.destroy(self.runtime);
        std.testing.allocator.destroy(self.listener);
    }
};

fn receive_ping(io: Io, listener: *Listener, address: Io.net.IpAddress) !void {
    const local: Io.net.IpAddress = switch (address) {
        .ip4 => .{ .ip4 = .loopback(0) },
        .ip6 => .{ .ip6 = .loopback(0) },
    };
    const socket = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer socket.close(io);
    const timeout: Io.Timeout = .{ .duration = .{
        .raw = .fromMilliseconds(1500),
        .clock = .awake,
    } };
    const query = "d1:ad2:id20:abcdefghijklmnopqrste1:q4:ping2:roi1e1:t2:p01:y1:qe";
    try socket.sendTimeout(io, &address, query, timeout);
    var bytes: [512]u8 = undefined;
    const packet = try socket.receiveTimeout(io, &bytes, timeout);
    try std.testing.expect(packet.from.eql(&address));
    try std.testing.expect(std.mem.indexOf(u8, packet.data, "1:t2:p0") != null);
    const poll_ms = 50;
    const publication_cycles_max = 3;
    const attempts_max = publication_cycles_max * server.maintenance_interval_ms / poll_ms;
    for (0..attempts_max) |_| {
        const observed = try listener.snapshot(io);
        if (observed.phase != .listening) return error.DhtListenerNotListening;
        if (observed.traffic.sent != 0) return;
        try io.sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.DhtListenerSnapshotStale;
}

test {
    _ = @import("node.zig");
    _ = @import("settings.zig");
    _ = @import("torrents.zig");
    _ = @import("torrent_search.zig");
}

test "DHT listener: real UDP live snapshot graceful stop and restart use warmed pool" {
    const harness = try Harness.init();
    defer harness.deinit();
    const io = harness.runtime.io();
    const before = harness.runtime.pool.snapshot();
    const initial = try harness.listener.snapshot(io);
    try std.testing.expectEqual(Phase.stopped, initial.phase);
    const opened = try harness.listener.start(io, .{ .address = .{ .ip4 = .loopback(0) } });
    try std.testing.expectEqual(Phase.listening, opened.phase);
    const address = opened.bound_address orelse return error.MissingListenerAddress;
    try std.testing.expect(address.getPort() != 0);
    try std.testing.expectError(error.DhtListenerAlreadyRunning, harness.listener.start(io, .{
        .address = address,
    }));
    try receive_ping(io, harness.listener, address);
    const stopped = try harness.listener.stop(io);
    try std.testing.expectEqual(Phase.stopped, stopped.phase);
    try std.testing.expectEqual(@as(u64, 1), stopped.traffic.received);
    try std.testing.expectEqual(@as(u64, 1), stopped.traffic.sent);
    try std.testing.expectEqual(stopped, try harness.listener.stop(io));
    _ = try harness.listener.start(io, .{ .address = address });
    _ = try harness.listener.stop(io);
    try harness.runtime.quiesce();
    const after = harness.runtime.pool.snapshot();
    try std.testing.expectEqual(@as(u32, 0), after.used);
    try std.testing.expectEqual(before.denied, after.denied);
    try std.testing.expectEqual(after.calls - before.calls, after.releases - before.releases);
}

test "DHT listener: bind failure publishes error joins task and permits retry" {
    const harness = try Harness.init();
    defer harness.deinit();
    const io = harness.runtime.io();
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const occupied = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer occupied.close(io);
    try std.testing.expectError(error.AddressInUse, harness.listener.start(io, .{
        .address = occupied.address,
    }));
    const failed = try harness.listener.snapshot(io);
    try std.testing.expectEqual(Phase.failed, failed.phase);
    try std.testing.expectEqualStrings("AddressInUse", failed.error_name);
    try std.testing.expect(harness.listener.future == null);
    const retried = try harness.listener.start(io, .{ .address = local });
    try std.testing.expectEqual(Phase.listening, retried.phase);
    _ = try harness.listener.stop(io);
}

fn test_cache_path(temporary: std.testing.TmpDir, output: []u8) ![]const u8 {
    return std.fmt.bufPrint(output, ".zig-cache/tmp/{s}/listener", .{temporary.sub_path});
}

test "DHT listener: graceful stop synchronizes cache releases lock and preserves identity" {
    const harness = try Harness.init();
    defer harness.deinit();
    const io = harness.runtime.io();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var path_buffer: [128]u8 = undefined;
    const path = try test_cache_path(temporary, &path_buffer);
    const first = try harness.listener.start(io, .{
        .address = .{ .ip4 = .loopback(0) },
        .cache_directory = path,
    });
    try std.testing.expect(first.cache_enabled);
    _ = try harness.listener.stop(io);
    var source: [128]u8 = undefined;
    const persisted = try temporary.dir.readFile(io, "listener/routing.bin", &source);
    try std.testing.expectEqual(@as(usize, 64), persisted.len);
    try std.testing.expectEqualSlices(u8, &first.node_id, persisted[8..28]);
    const second = try harness.listener.start(io, .{
        .address = first.bound_address.?,
        .cache_directory = path,
    });
    try std.testing.expectEqualSlices(u8, &first.node_id, &second.node_id);
    _ = try harness.listener.stop(io);
    var store: cache_store.Store = undefined;
    in_place.assign_defaults(cache_store.Store, &store);
    defer store.close(io);
    try store.open(io, path);
}

test "DHT listener: shutdown disk error propagates after handles and tasks close" {
    const harness = try Harness.init();
    defer harness.deinit();
    const io = harness.runtime.io();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var path_buffer: [128]u8 = undefined;
    const path = try test_cache_path(temporary, &path_buffer);
    const opened = try harness.listener.start(io, .{
        .address = .{ .ip4 = .loopback(0) },
        .cache_directory = path,
    });
    const file = try temporary.dir.createFile(io, "listener/routing.bin", .{});
    try file.writePositionalAll(io, "unrelated", 0);
    file.close(io);
    try std.testing.expectError(error.DhtCacheInvalid, harness.listener.stop(io));
    const failed = try harness.listener.snapshot(io);
    try std.testing.expectEqual(Phase.failed, failed.phase);
    try std.testing.expectEqualStrings("DhtCacheInvalid", failed.error_name);
    try std.testing.expect(harness.listener.future == null);
    try std.testing.expect(harness.listener.cache.directory == null);
    const rebound = try opened.bound_address.?.bind(io, .{ .mode = .dgram, .protocol = .udp });
    rebound.close(io);
    var bytes: [32]u8 = undefined;
    const preserved = try temporary.dir.readFile(io, "listener/routing.bin", &bytes);
    try std.testing.expectEqualStrings("unrelated", preserved);
}

fn overlap(first: []const u8, second: []const u8) bool {
    if (first.len == 0 or second.len == 0) return false;
    const first_start = @intFromPtr(first.ptr);
    const second_start = @intFromPtr(second.ptr);
    return if (first_start <= second_start)
        second_start - first_start < first.len
    else
        first_start - second_start < second.len;
}

test "DHT listener: aliased cache path is refused without changing lifecycle state" {
    const listener = try std.testing.allocator.create(Listener);
    defer std.testing.allocator.destroy(listener);
    in_place.assign_defaults(@TypeOf(listener.*), listener);
    const path = listener.cache.input[0..5];
    @memcpy(path, "cache");
    try std.testing.expectError(error.BufferOverlap, listener.start(testing_io, .{
        .address = .{ .ip4 = .loopback(0) },
        .cache_directory = path,
    }));
    try std.testing.expectEqualStrings("cache", path);
    try std.testing.expectEqual(Phase.stopped, (try listener.snapshot(testing_io)).phase);
}

const HeldWorkers = struct {
    ready: Io.Event = .unset,
    release: Io.Event = .unset,
    count: std.atomic.Value(u32) = .init(0),

    fn run(io: Io, self: *HeldWorkers) void {
        if (self.count.fetchAdd(1, .acq_rel) + 1 == @import("../io/runtime.zig").workers_max)
            self.ready.set(io);
        self.release.wait(io) catch {};
    }
};

test "DHT listener: exhausted workers refuse startup and release cache ownership" {
    const harness = try Harness.init();
    defer harness.deinit();
    const io = harness.runtime.io();
    var held: HeldWorkers = .{};
    var group: Io.Group = .init;
    defer group.cancel(io);
    for (0..@import("../io/runtime.zig").tasks_max) |_|
        try group.concurrent(io, HeldWorkers.run, .{ io, &held });
    try held.ready.wait(io);
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var path_buffer: [128]u8 = undefined;
    const path = try test_cache_path(temporary, &path_buffer);
    try std.testing.expectError(error.ConcurrencyUnavailable, harness.listener.start(io, .{
        .address = .{ .ip4 = .loopback(0) },
        .cache_directory = path,
    }));
    try std.testing.expect(harness.listener.future == null);
    try std.testing.expect(harness.listener.cache.directory == null);
    const failed = try harness.listener.snapshot(io);
    try std.testing.expectEqual(Phase.failed, failed.phase);
    try std.testing.expectEqualStrings("ConcurrencyUnavailable", failed.error_name);
    try std.testing.expectError(error.ConcurrencyUnavailable, harness.listener.stop(io));
    held.release.set(io);
    try group.await(io);
    _ = try harness.listener.start(io, .{
        .address = .{ .ip4 = .loopback(0) },
        .cache_directory = path,
    });
    _ = try harness.listener.stop(io);
    try harness.runtime.quiesce();
    try std.testing.expectEqual(@as(u32, 0), harness.runtime.pool.snapshot().used);
}

test "DHT listener: unexpected task cancellation closes socket cache and permits restart" {
    const harness = try Harness.init();
    defer harness.deinit();
    const io = harness.runtime.io();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var path_buffer: [128]u8 = undefined;
    const path = try test_cache_path(temporary, &path_buffer);
    const opened = try harness.listener.start(io, .{
        .address = .{ .ip4 = .loopback(0) },
        .cache_directory = path,
    });
    if (harness.listener.future) |*future| future.cancel(io);
    const failed = try harness.listener.snapshot(io);
    try std.testing.expectEqual(Phase.failed, failed.phase);
    try std.testing.expectEqualStrings("Canceled", failed.error_name);
    try std.testing.expect(harness.listener.cache.directory == null);
    try std.testing.expectError(error.Canceled, harness.listener.stop(io));
    _ = try harness.listener.start(io, .{
        .address = opened.bound_address.?,
        .cache_directory = path,
    });
    _ = try harness.listener.stop(io);
}

test "DHT listener: startup cache failure remains explicit through stop and allows recovery" {
    const harness = try Harness.init();
    defer harness.deinit();
    const io = harness.runtime.io();
    try std.testing.expectError(error.DhtCachePathInvalid, harness.listener.start(io, .{
        .address = .{ .ip4 = .loopback(0) },
        .cache_directory = "a\x00b",
    }));
    const failed = try harness.listener.snapshot(io);
    try std.testing.expectEqual(Phase.failed, failed.phase);
    try std.testing.expectEqualStrings("DhtCachePathInvalid", failed.error_name);
    try std.testing.expectError(error.DhtCachePathInvalid, harness.listener.stop(io));
    try std.testing.expect(harness.listener.cache.directory == null);
    _ = try harness.listener.start(io, .{ .address = .{ .ip4 = .loopback(0) } });
    _ = try harness.listener.stop(io);
}

test "DHT listener: read only node does not answer real incoming UDP queries" {
    const harness = try Harness.init();
    defer harness.deinit();
    const io = harness.runtime.io();
    const opened = try harness.listener.start(io, .{
        .address = .{ .ip4 = .loopback(0) },
        .read_only = true,
    });
    const address = opened.bound_address orelse return error.MissingListenerAddress;
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const socket = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer socket.close(io);
    const timeout: Io.Timeout = .{ .duration = .{
        .raw = .fromMilliseconds(100),
        .clock = .awake,
    } };
    try socket.sendTimeout(io, &address, "d1:ad2:id20:abcdefghijklmnopqrste1:q4:ping1:t2:ro1:y1:qe", timeout);
    var bytes: [512]u8 = undefined;
    try std.testing.expectError(error.Timeout, socket.receiveTimeout(io, &bytes, timeout));
    const stopped = try harness.listener.stop(io);
    try std.testing.expectEqual(@as(u64, 0), stopped.traffic.sent);
    try std.testing.expectEqual(@as(u64, 1), stopped.traffic.received);
}

const LoopbackNetwork = struct {
    const Runtime = @import("../io/runtime.zig").Runtime;
    const nodes_len = 3;
    runtime: *Runtime,
    listeners: [nodes_len]*Listener,
    addresses: [nodes_len]Io.net.IpAddress,

    fn init(self: *LoopbackNetwork) !void {
        const allocator = std.testing.allocator;
        self.runtime = try allocator.create(Runtime);
        errdefer allocator.destroy(self.runtime);
        try self.runtime.init();
        errdefer self.runtime.deinit();
        for (&self.listeners) |*slot| {
            slot.* = try allocator.create(Listener);
            in_place.assign_defaults(Listener, slot.*);
        }
        const io = self.runtime.io();
        for (&self.listeners, &self.addresses, 0..) |listener, *address, index| {
            const opened = try listener.start(io, .{
                .address = .{ .ip4 = .loopback(0) },
                .bootstrap = if (index == 0) null else self.addresses[0],
            });
            address.* = opened.bound_address orelse return error.MissingListenerAddress;
        }
    }

    fn deinit(self: *LoopbackNetwork) void {
        const io = self.runtime.io();
        for (self.listeners) |listener| {
            listener.close(io);
            std.testing.allocator.destroy(listener);
        }
        self.runtime.deinit();
        std.testing.allocator.destroy(self.runtime);
    }

    fn runtime_io(self: *LoopbackNetwork) Io {
        return self.runtime.io();
    }

    fn wait_routes(self: *LoopbackNetwork) !void {
        const poll_ms = 50;
        for (0..400) |_| {
            const first = try self.listeners[0].snapshot(self.runtime_io());
            const second = try self.listeners[1].snapshot(self.runtime_io());
            const third = try self.listeners[2].snapshot(self.runtime_io());
            if (first.contacts_len >= 2 and second.contacts_len >= 1 and third.contacts_len >= 1)
                return;
            try self.runtime_io().sleep(.fromMilliseconds(poll_ms), .awake);
        }
        return error.DhtRoutesNotConverged;
    }
};

const loopback_client_id: [20]u8 = @splat(0x5a);

fn loopback_timing(io: Io) query_driver.Timing {
    return .{ .deadline_ms = query_driver.now_ms(io) + 5000, .timeout_ms = 1000 };
}

fn loopback_get(
    network: *LoopbackNetwork,
    target: [20]u8,
    kind: item_lookup.Kind,
) item_lookup.GetOptions {
    return .{
        .node_id = loopback_client_id,
        .target = target,
        .kind = kind,
        .salt = if (kind == .mutable) "loopback" else "",
        .seeds = .{ .bootstrap = network.addresses[0] },
        .timing = loopback_timing(network.runtime_io()),
    };
}

fn create_zeroed(comptime T: type) !*T {
    const value = try std.testing.allocator.create(T);
    in_place.assign_defaults(@TypeOf(value.*), value);
    return value;
}

test "DHT listener client: loopback BEP44 immutable put then get across three nodes" {
    var network: LoopbackNetwork = undefined;
    try network.init();
    defer network.deinit();
    try network.wait_routes();
    const io = network.runtime_io();
    const workspace = try create_zeroed(item_lookup.Workspace);
    defer std.testing.allocator.destroy(workspace);
    const value = "12:Hello World!";
    const target = @import("mutable_item.zig").immutable_target(value);
    try std.testing.expectError(
        error.DhtItemNotFound,
        item_lookup.get(io, loopback_get(&network, target, .immutable), workspace),
    );
    const stored = try item_lookup.put(io, .{
        .value = value,
        .timing = loopback_timing(io),
    }, workspace);
    try std.testing.expect(stored.acknowledged >= 2);
    try std.testing.expectEqual(stored.attempted, stored.acknowledged);
    in_place.assign_defaults(@TypeOf(workspace.*), workspace);
    const found = try network.listeners[1].get_item(io, .{
        .client = .{ .timing = loopback_timing(io) },
        .target = target,
        .kind = .immutable,
    }, workspace);
    try std.testing.expectEqualStrings(value, found.value);
    try std.testing.expect(found.seq == null);
    for (0..100) |_| {
        const traffic = (try network.listeners[0].snapshot(io)).traffic;
        try std.testing.expectEqual(@as(u64, 0), traffic.amplification_dropped);
        if (traffic.amplification_withheld != 0) return;
        try io.sleep(.fromMilliseconds(50), .awake);
    }
    return error.DhtWithheldReplyNotObserved;
}

fn signed_put(
    io: Io,
    key_pair: std.crypto.sign.Ed25519.KeyPair,
    seq: i64,
    cas: ?i64,
) !item_lookup.PutOptions {
    const mutable_item = @import("mutable_item.zig");
    const value = switch (seq) {
        1 => "i1e",
        2 => "i2e",
        else => "i3e",
    };
    return .{
        .value = value,
        .signing = .{
            .key = key_pair.public_key.toBytes(),
            .signature = try mutable_item.sign(key_pair, .{
                .salt = "loopback",
                .seq = seq,
                .value = value,
            }),
            .seq = seq,
            .salt = "loopback",
            .cas = cas,
        },
        .timing = loopback_timing(io),
    };
}

test "DHT listener client: loopback BEP44 mutable put cas and seq filtered get" {
    var network: LoopbackNetwork = undefined;
    try network.init();
    defer network.deinit();
    try network.wait_routes();
    const io = network.runtime_io();
    const workspace = try create_zeroed(item_lookup.Workspace);
    defer std.testing.allocator.destroy(workspace);
    const key_pair = try std.crypto.sign.Ed25519.KeyPair.generateDeterministic(@splat(0x42));
    const key = key_pair.public_key.toBytes();
    const target = @import("mutable_item.zig").mutable_target(key, "loopback");
    const options = loopback_get(&network, target, .mutable);
    try std.testing.expectError(error.DhtItemNotFound, item_lookup.get(io, options, workspace));
    _ = try item_lookup.put(io, try signed_put(io, key_pair, 1, null), workspace);
    in_place.assign_defaults(@TypeOf(workspace.*), workspace);
    const first = try item_lookup.get(io, loopback_get(&network, target, .mutable), workspace);
    try std.testing.expectEqual(@as(?i64, 1), first.seq);
    try std.testing.expectEqualStrings("i1e", first.value);
    const updated = try item_lookup.put(io, try signed_put(io, key_pair, 2, 1), workspace);
    try std.testing.expect(updated.acknowledged >= 1);
    try std.testing.expectError(
        error.DhtItemCasMismatch,
        item_lookup.put(io, try signed_put(io, key_pair, 3, 1), workspace),
    );
    var filtered = loopback_get(&network, target, .mutable);
    filtered.seq_min = 2;
    try std.testing.expectError(error.DhtItemNotFound, item_lookup.get(io, filtered, workspace));
    filtered = loopback_get(&network, target, .mutable);
    filtered.seq_min = 1;
    const latest = try item_lookup.get(io, filtered, workspace);
    try std.testing.expectEqual(@as(?i64, 2), latest.seq);
    try std.testing.expectEqualStrings("i2e", latest.value);
    try std.testing.expectEqualSlices(u8, &key, &latest.key.?);
}

fn announce_seed(
    io: Io,
    socket: Io.net.Socket,
    address: Io.net.IpAddress,
    info_hash: [20]u8,
    token: []const u8,
) !void {
    var output: [512]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    try writer.writeAll("d1:ad2:id20:");
    try writer.writeAll(&loopback_client_id);
    try writer.writeAll("9:info_hash20:");
    try writer.writeAll(&info_hash);
    try writer.print("4:porti6881e4:seedi1e5:token{d}:", .{token.len});
    try writer.writeAll(token);
    try writer.writeAll("e1:q13:announce_peer2:roi1e1:t4:ann01:y1:qe");
    const finish_ms = query_driver.now_ms(io) + 2000;
    try socket.sendTimeout(io, &address, writer.buffered(), query_driver.deadline(finish_ms));
    var bytes: [512]u8 = undefined;
    var nodes: [64]@import("../bencode.zig").Node = undefined;
    for (0..8) |_| {
        const packet = try socket.receiveTimeout(io, &bytes, query_driver.deadline(finish_ms));
        if (!packet.from.eql(&address)) continue;
        const parsed = message.envelope(packet.data, &nodes) catch continue;
        if (!std.mem.eql(u8, parsed.transaction, "ann0")) continue;
        const response = try message.decode_announce(parsed);
        if (response != .success) return error.DhtAnnounceRejected;
        return;
    }
    return error.DhtAnnounceMissing;
}

fn announce_everywhere(io: Io, workspace: *scrape_lookup.Workspace, info_hash: [20]u8) !u8 {
    const socket = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).bind(io, .{
        .mode = .dgram,
        .protocol = .udp,
    });
    defer socket.close(io);
    var announced: u8 = 0;
    const candidates = &workspace.candidates;
    const records = candidates.records[0..candidates.len];
    for (records, workspace.tokens[0..candidates.len]) |record, token| {
        if (record.status != .done or !token.valid) continue;
        try announce_seed(io, socket, record.address, info_hash, token.slice());
        announced += 1;
    }
    return announced;
}

test "DHT listener client: loopback BEP33 scrape estimates and BEP51 crawl interval" {
    var network: LoopbackNetwork = undefined;
    try network.init();
    defer network.deinit();
    try network.wait_routes();
    const io = network.runtime_io();
    const workspace = try create_zeroed(scrape_lookup.Workspace);
    defer std.testing.allocator.destroy(workspace);
    const info_hash: [20]u8 = @splat(0x3c);
    const empty = try scrape_lookup.scrape(io, .{
        .node_id = loopback_client_id,
        .info_hash = info_hash,
        .seeds = .{ .bootstrap = network.addresses[0] },
        .timing = loopback_timing(io),
    }, workspace);
    try std.testing.expect(empty.responders >= 2);
    try std.testing.expectEqual(@as(f64, 0), empty.seeds);
    try std.testing.expect(try announce_everywhere(io, workspace, info_hash) >= 2);
    const estimate = try network.listeners[2].scrape(io, .{
        .client = .{ .bootstrap = network.addresses[0], .timing = loopback_timing(io) },
        .info_hash = info_hash,
    }, workspace);
    try std.testing.expect(estimate.responders >= 2);
    try std.testing.expectApproxEqAbs(@as(f64, 1), estimate.seeds, 0.5);
    try std.testing.expect(estimate.peers < 0.5);
    const crawl = try create_zeroed(sample_crawl.Workspace);
    defer std.testing.allocator.destroy(crawl);
    const request: sample_crawl.Options = .{
        .node_id = loopback_client_id,
        .target = info_hash,
        .seeds = .{ .bootstrap = network.addresses[0] },
        .timing = loopback_timing(io),
    };
    const first = try sample_crawl.crawl(io, request, crawl);
    try std.testing.expect(first.responded >= 2);
    try std.testing.expectEqual(@as(usize, 1), first.infohashes.len);
    try std.testing.expectEqualSlices(u8, &info_hash, &first.infohashes[0]);
    var repeated = request;
    repeated.timing = loopback_timing(io);
    const second = try sample_crawl.crawl(io, repeated, crawl);
    try std.testing.expectEqual(@as(u16, 0), second.added);
    try std.testing.expectEqual(@as(u8, 0), second.queried);
    try std.testing.expect(second.skipped >= 1);
}

test "DHT listener client: stopped listener refuses client operations explicitly" {
    const listener = try create_zeroed(Listener);
    defer std.testing.allocator.destroy(listener);
    const workspace = try create_zeroed(item_lookup.Workspace);
    defer std.testing.allocator.destroy(workspace);
    try std.testing.expectError(error.DhtListenerNotListening, listener.get_item(
        testing_io,
        .{
            .client = .{ .timing = .{ .deadline_ms = 0, .timeout_ms = 1 } },
            .target = @splat(0),
            .kind = .immutable,
        },
        workspace,
    ));
}

test "DHT listener: queries are answered while a router name is still resolving" {
    const harness = try Harness.init();
    defer harness.deinit();
    const io = harness.runtime.io();
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const silent_resolver = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer silent_resolver.close(io);
    const opened = try harness.listener.start(io, .{
        .address = local,
        .routers = &bootstrap_module.default_routers,
        .resolver = silent_resolver.address,
    });
    const socket = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer socket.close(io);
    const query = "d1:ad2:id20:abcdefghijklmnopqrste1:q4:ping2:roi1e1:t2:p01:y1:qe";
    const timeout: Io.Timeout = .{ .duration = .{
        .raw = .fromMilliseconds(500),
        .clock = .awake,
    } };
    try socket.sendTimeout(io, &opened.bound_address.?, query, timeout);
    var bytes: [512]u8 = undefined;
    const packet = try socket.receiveTimeout(io, &bytes, timeout);
    try std.testing.expect(std.mem.indexOf(u8, packet.data, "1:t2:p0") != null);
}

test "DHT listener: the saved table holds the first node as soon as it is published" {
    const first = try Harness.init();
    defer first.deinit();
    const second = try Harness.init();
    defer second.deinit();
    const io = first.runtime.io();
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const opened = try first.listener.start(io, .{ .address = local });
    _ = try second.listener.start(second.runtime.io(), .{
        .address = local,
        .bootstrap = opened.bound_address,
    });
    const poll_ms = 10;
    for (0..1000) |_| {
        if ((try second.listener.snapshot(second.runtime.io())).contacts_len != 0) break;
        try io.sleep(.fromMilliseconds(poll_ms), .awake);
    } else return error.DhtRoutesNotConverged;
    try io.sleep(.fromMilliseconds(100), .awake);
    var output: [cache_codec.bytes_max]u8 = undefined;
    const saved = try second.listener.save_table(second.runtime.io(), &output);
    try std.testing.expectEqual(@as(u16, 1), (try cache_codec.decode(saved)).count);
}

test "DHT listener: stopping during a router lookup does not wait for the resolver" {
    const harness = try Harness.init();
    defer harness.deinit();
    const io = harness.runtime.io();
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const silent_resolver = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer silent_resolver.close(io);
    var query: [512]u8 = undefined;
    for (0..2) |_| {
        _ = try harness.listener.start(io, .{
            .address = local,
            .routers = &bootstrap_module.default_routers,
            .resolver = silent_resolver.address,
            .router_timeout_ms = bootstrap_module.router_timeout_ms_max,
        });
        _ = try silent_resolver.receiveTimeout(io, &query, .{ .duration = .{
            .raw = .fromMilliseconds(1500),
            .clock = .awake,
        } });
        const started_ms = query_driver.now_ms(io);
        const stopped = try harness.listener.stop(io);
        try std.testing.expectEqual(Phase.stopped, stopped.phase);
        try std.testing.expect(query_driver.now_ms(io) - started_ms < 1500);
    }
    try harness.runtime.quiesce();
    try std.testing.expectEqual(@as(u32, 0), harness.runtime.pool.snapshot().used);
}
