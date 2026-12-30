const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const webseed = @import("../webseed/root.zig");
const staging = @import("../storage/piece_stage.zig");
const swarm = @import("swarm.zig");

pub const Source = struct {
    url: []const u8,
    address: ?Io.net.IpAddress = null,
    kind: webseed.metadata.Kind = .url_list,
};
pub const Sources = struct {
    stage: ?staging.Stage = null,
    synced_generation: u64 = 0,
    timeout_ms: u32 align(8) = 3000,
    connections_max: u32 align(8) = 1,
    catalog: webseed.catalog.Catalog = .{},
    table: webseed.table.Table = .{},
    addresses: [webseed.catalog.capacity]Io.net.IpAddress = undefined,
    snapshot: webseed.table.Snapshot = undefined,
    stage_workspace: staging.Workspace = undefined,
    workspace: webseed.Workspace = undefined,

    pub fn prepare(self: *Sources, io: Io, input: []const Source) !void {
        if (input.len > webseed.catalog.capacity) return error.TooManyWebseeds;
        if (overlap(std.mem.asBytes(self), std.mem.sliceAsBytes(input)))
            return error.OverlappingBuffers;
        for (input) |source| {
            if (overlap(std.mem.asBytes(self), source.url)) return error.OverlappingBuffers;
            if (source.address) |address|
                try @import("../net/utp/address.zig").validate_peer(address);
        }
        self.close();
        if (input.len == 0 and self.untouched()) return;
        self.reset_catalog();
        errdefer self.reset_catalog();
        for (input) |source| {
            if (source.address) |address| try self.add_addressed(source, address);
            _ = try self.table.add(io, .{
                .bytes = source.url,
                .kind = source.kind,
                .address = source.address,
            });
        }
        self.synced_generation = self.table.current_generation();
        if (self.catalog.count != 0) try self.open_stage(io);
    }

    pub fn untouched(self: *const Sources) bool {
        return self.catalog.count == 0 and self.table.count == 0 and
            self.table.current_generation() == 0 and self.synced_generation == 0;
    }

    fn open_stage(self: *Sources, io: Io) !void {
        in_place.assign_defaults(webseed.Workspace, &self.workspace);
        self.stage = try staging.Stage.open(io, &self.stage_workspace);
    }

    fn add_addressed(self: *Sources, source: Source, address: Io.net.IpAddress) !void {
        const previous_count = self.catalog.count;
        const index = try self.catalog.add(.{
            .bytes = source.url,
            .provenance = .explicit_user,
            .kind = source.kind,
        });
        if (index < previous_count and !address.eql(&self.addresses[index]))
            return error.InvalidWebseedCatalog;
        self.addresses[index] = address;
    }

    fn reset_catalog(self: *Sources) void {
        in_place.assign_defaults(@TypeOf(self.catalog), &self.catalog);
        in_place.assign_field(Sources, self, "table");
        self.synced_generation = 0;
    }

    pub fn pending(self: *const Sources) bool {
        return self.table.current_generation() != self.synced_generation;
    }

    pub fn sync(self: *Sources, io: Io) !webseed.table.SyncReport {
        const generation = self.table.current_generation();
        if (generation == self.synced_generation) return .{};
        self.table.snapshot(io, &self.snapshot);
        const report = try webseed.table.sync_catalog(
            &self.catalog,
            &self.addresses,
            &self.snapshot,
        );
        if (self.stage == null and self.catalog.count != 0) try self.open_stage(io);
        self.synced_generation = self.snapshot.generation;
        return report;
    }

    pub fn view(self: *Sources, tls_root_der: []const u8) ?swarm.Webseeds {
        if (self.catalog.count == 0) return null;
        const stage = if (self.stage) |*value| value else return null;
        return .{
            .catalog = &self.catalog,
            .workspace = &self.workspace,
            .stage = stage,
            .addresses = &self.addresses,
            .route = .direct,
            .metadata_authenticated = true,
            .tls_root_der = tls_root_der,
            .timeout_ms = self.timeout_ms,
            .connections_max = self.connections_max,
            .owner = self,
        };
    }

    pub fn close(self: *Sources) void {
        if (self.stage) |*stage| stage.close();
        self.stage = null;
    }
};

pub fn local_network_allowed(webseeds: ?swarm.Webseeds) bool {
    const value = webseeds orelse return false;
    return value.catalog.local_network_allowed;
}

fn overlap(first: []const u8, second: []const u8) bool {
    if (first.len == 0 or second.len == 0) return false;
    const a = @intFromPtr(first.ptr);
    const b = @intFromPtr(second.ptr);
    return if (a <= b) b - a < first.len else a - b < second.len;
}

test "webseed sources: local web seed admission follows only the catalog opt-in" {
    try std.testing.expect(!local_network_allowed(null));
    const sources = try std.testing.allocator.create(Sources);
    defer std.testing.allocator.destroy(sources);
    sources.catalog = .{};
    const view: swarm.Webseeds = .{
        .catalog = &sources.catalog,
        .workspace = &sources.workspace,
        .stage = undefined,
        .addresses = &.{},
        .route = .direct,
        .metadata_authenticated = true,
    };
    try std.testing.expect(!local_network_allowed(view));
    sources.catalog.local_network_allowed = true;
    try std.testing.expect(local_network_allowed(view));
}

test "webseed sources: startup owns URLs and staging preserves bans until removal" {
    const sources = try std.testing.allocator.create(Sources);
    defer std.testing.allocator.destroy(sources);
    in_place.assign_defaults(@TypeOf(sources.*), sources);
    defer sources.close();
    var url: [18]u8 = "http://localhost/x".*;
    try sources.prepare(testing_io, &.{.{
        .url = &url,
        .address = .{ .ip4 = .loopback(8080) },
    }});
    @memset(&url, 0);
    const options = sources.view(&.{}) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("http://localhost/x", try options.catalog.url_bytes(0));
    try options.catalog.ban(0);
    try std.testing.expect(sources.view(&.{}).?.catalog.disabled[0]);
    sources.close();
    try std.testing.expect(sources.view(&.{}) == null);
}

test "webseed sources: reject conflicting endpoints and invalid peers before staging" {
    const sources = try std.testing.allocator.create(Sources);
    defer std.testing.allocator.destroy(sources);
    in_place.assign_defaults(@TypeOf(sources.*), sources);
    defer sources.close();
    try std.testing.expectError(error.InvalidWebseedCatalog, sources.prepare(testing_io, &.{
        .{ .url = "http://a/x", .address = .{ .ip4 = .loopback(1) } },
        .{ .url = "http://a/x", .address = .{ .ip4 = .loopback(2) } },
    }));
    try std.testing.expect(sources.stage == null);
    try std.testing.expectError(error.InvalidPort, sources.prepare(testing_io, &.{.{
        .url = "http://a/x",
        .address = .{ .ip4 = .loopback(0) },
    }}));
    try std.testing.expect(sources.stage == null);
}

fn refresh_while_stopped(io: Io, webseeds: swarm.Webseeds) Io.Cancelable!bool {
    io.sleep(.fromSeconds(60), .awake) catch io.recancel();
    const refreshed = webseeds.refresh(io);
    try io.checkCancel();
    return refreshed;
}

test "webseed sources: a stop order that interrupts an update still stops the task" {
    const io = testing_io;
    const sources = try std.testing.allocator.create(Sources);
    defer std.testing.allocator.destroy(sources);
    in_place.assign_defaults(@TypeOf(sources.*), sources);
    defer sources.close();
    _ = try sources.table.add(io, .{
        .bytes = "http://localhost/x",
        .kind = .url_list,
        .address = .{ .ip4 = .loopback(8080) },
    });
    const webseeds: swarm.Webseeds = .{
        .catalog = &sources.catalog,
        .workspace = &sources.workspace,
        .stage = undefined,
        .addresses = &.{},
        .route = .direct,
        .metadata_authenticated = true,
        .owner = sources,
    };
    var refreshing = try io.concurrent(refresh_while_stopped, .{ io, webseeds });
    try std.testing.expectError(error.Canceled, refreshing.cancel(io));
    try std.testing.expect(sources.pending());
    _ = webseeds.refresh(io);
    try std.testing.expect(!sources.pending());
    try std.testing.expect(sources.stage != null);
}

const HttpSeedServer = struct {
    io: Io,
    listener: *Io.net.Server,
    connections: u32,
    busy: bool,
    requests: u32 = 0,

    fn run(self: *HttpSeedServer) !void {
        for (0..self.connections) |_| {
            const stream = try self.listener.accept(self.io);
            defer stream.close(self.io);
            var input: [4096]u8 = undefined;
            var reader = stream.reader(self.io, &input);
            const line = try reader.interface.takeDelimiterInclusive('\n');
            try std.testing.expect(std.mem.indexOf(u8, line, "info_hash=") != null);
            const piece_one = std.mem.indexOf(u8, line, "&piece=1 ") != null;
            while (true) {
                const header = try reader.interface.takeDelimiterInclusive('\n');
                if (std.mem.eql(u8, header, "\r\n")) break;
            }
            self.requests += 1;
            var output: [256]u8 = undefined;
            var writer = stream.writer(self.io, &output);
            const response = if (self.busy)
                "HTTP/1.1 503 Service Unavailable\r\nContent-Length: 3\r\n\r\n120"
            else if (piece_one)
                "HTTP/1.1 200 OK\r\nContent-Length: 3\r\n\r\nefg"
            else
                "HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\nabcd";
            try writer.interface.writeAll(response);
            try writer.interface.flush();
        }
    }
};

const HttpSeedSetup = struct {
    sources: Sources = .{},
    swarm_workspace: swarm.Workspace = undefined,
    data: [41]u8 = undefined,
    files: [1]@import("../torrent/metainfo.zig").File = undefined,

    fn torrent(self: *HttpSeedSetup) @import("../torrent/metainfo.zig").Torrent {
        self.data[0] = 'f';
        std.crypto.hash.Sha1.hash("abcd", self.data[1..21], .{});
        std.crypto.hash.Sha1.hash("efg", self.data[21..41], .{});
        self.files = .{.{
            .length_bytes = 7,
            .path_components_start = 0,
            .path_components_count = 0,
        }};
        return .{
            .source = &self.data,
            .files = &self.files,
            .path_components = &.{},
            .announce = .{},
            .info = .{},
            .name = .{ .start = 0, .end = 1 },
            .pieces = .{ .start = 1, .end = 41 },
            .length_bytes = 7,
            .piece_length_bytes = 4,
            .info_hash = @splat(0x5a),
        };
    }
};

test "webseed sources: BEP 17 http seeds download pieces after a busy seed backs off" {
    const io = testing_io;
    const setup = try std.testing.allocator.create(HttpSeedSetup);
    defer std.testing.allocator.destroy(setup);
    in_place.assign_defaults(@TypeOf(setup.*), setup);
    defer setup.sources.close();
    const torrent = setup.torrent();
    var busy_listener = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer busy_listener.deinit(io);
    var seed_listener = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer seed_listener.deinit(io);
    var busy_url: [64]u8 = undefined;
    var seed_url: [64]u8 = undefined;
    const busy_address = busy_listener.socket.address;
    const seed_address = seed_listener.socket.address;
    const pattern = "http://127.0.0.1:{d}/s";
    try setup.sources.prepare(io, &.{ .{
        .url = try std.fmt.bufPrint(&busy_url, pattern, .{busy_address.getPort()}),
        .address = busy_address,
        .kind = .http_seed,
    }, .{
        .url = try std.fmt.bufPrint(&seed_url, pattern, .{seed_address.getPort()}),
        .address = seed_address,
        .kind = .http_seed,
    } });
    var busy: HttpSeedServer = .{
        .io = io,
        .listener = &busy_listener,
        .connections = 1,
        .busy = true,
    };
    var seed: HttpSeedServer = .{
        .io = io,
        .listener = &seed_listener,
        .connections = 2,
        .busy = false,
    };
    var busy_future = try io.concurrent(HttpSeedServer.run, .{&busy});
    defer busy_future.cancel(io) catch {};
    var seed_future = try io.concurrent(HttpSeedServer.run, .{&seed});
    defer seed_future.cancel(io) catch {};
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "output", .{ .read = true });
    defer file.close(io);
    const started_ms = Io.Clock.awake.now(io).toMilliseconds();
    try swarm.transfer(io, torrent, .{
        .storage = .{ .single = file },
        .peers = &.{},
        .peer_id = @splat(1),
        .deadline_ms = started_ms + 5000,
        .peer_timeout_ms = 3000,
        .webseeds = setup.sources.view(&.{}).?,
    }, &setup.swarm_workspace);
    try busy_future.await(io);
    try seed_future.await(io);
    var actual: [7]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 7), try file.readPositionalAll(io, &actual, 0));
    try std.testing.expectEqualStrings("abcdefg", &actual);
    try std.testing.expectEqual(@as(u32, 2), seed.requests);
    const catalog = &setup.sources.catalog;
    try std.testing.expectEqual(@as(u32, 120), catalog.backoff[0].retry_sec);
    try std.testing.expect(catalog.retry_at_ms[0] >= started_ms + 120 * std.time.ms_per_s);
    try std.testing.expectError(error.SourceBackoff, catalog.admit_http_seed(0, started_ms));
    try std.testing.expect(!catalog.disabled[0]);
    try std.testing.expectEqual(@as(i64, 0), catalog.retry_at_ms[1]);
}
