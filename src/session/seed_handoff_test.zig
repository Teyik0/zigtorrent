const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const in_place = @import("../io/in_place.zig");
const tcp = @import("../net/tcp.zig");
const tcp_deadline = @import("../net/tcp_deadline.zig");
const wire = @import("../peer/message.zig");
const bencode = @import("../bencode.zig");
const merkle = @import("../torrent/merkle.zig");
const torrent_v1 = @import("../torrent/metainfo.zig");
const torrent_v2 = @import("../torrent/metainfo_v2.zig");
const files_module = @import("../storage/files.zig");
const storage_v2 = @import("../storage/v2.zig");
const swarm = @import("swarm.zig");
const seed = @import("seed.zig");
const v2_seed = @import("v2_seed.zig");
const v2_download = @import("v2_download.zig");
const seed_handoff = @import("seed_handoff.zig");
const monitor_module = @import("seed_monitor.zig");
const peer_stats = @import("peer_stats.zig");
const stream_module = @import("stream.zig");
const utp_stream = @import("../net/utp/stream.zig");
const incoming_listener = @import("incoming_listener.zig");
const utp_mux = @import("../net/utp/multiplexer.zig");
const engine_module = @import("engine.zig");

const piece_bytes = wire.block_bytes_max;
const v1_piece_count = 8;
const v2_piece_count = 2;
const timeout_ms = 15000;
const leecher_id: [20]u8 = @splat(7);
const seed_id: [20]u8 = @splat(5);
const downloader_id: [20]u8 = @splat(3);

fn now_ms(io: Io) i64 {
    return Io.Clock.awake.now(io).toMilliseconds();
}

fn duration(milliseconds: i64) Io.Timeout {
    return .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(milliseconds) } };
}

fn fill_pattern(data: []u8) void {
    for (data, 0..) |*byte, index| byte.* = @truncate((index *% 131) ^ (index >> 9));
}

fn full_mask(piece_count: u32) u8 {
    return @truncate(@as(u16, 0xff00) >> @intCast(piece_count));
}

fn piece_bit(index: u32) u8 {
    return @as(u8, 0x80) >> @intCast(index % 8);
}

const Link = union(enum) {
    tcp: Io.net.Stream,
    utp: utp_stream.Stream,

    fn close(self: *Link, io: Io) void {
        switch (self.*) {
            .tcp => |socket| socket.close(io),
            .utp => |*stream| stream.deinit(),
        }
    }

    fn channel(self: *Link, io: Io, frame: []u8, layout: wire.Layout) tcp.Channel {
        var result: tcp.Channel = .{ .frame = frame, .layout = layout };
        switch (self.*) {
            .tcp => |socket| result.network = .{
                .io = io,
                .stream = socket,
                .timeout = duration(timeout_ms),
            },
            .utp => |*stream| {
                result.utp = stream;
                result.utp_timeout = duration(timeout_ms);
            },
        }
        return result;
    }
};

const Endpoint = struct {
    server: ?Io.net.Server = null,
    listener: ?utp_stream.Listener = null,
    workspace: ?*utp_stream.Workspace = null,

    fn open(io: Io, transport: tcp.Transport) !Endpoint {
        const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        if (transport == .tcp) return .{ .server = try local.listen(io, .{}) };
        const workspace = try std.testing.allocator.create(utp_stream.Workspace);
        errdefer std.testing.allocator.destroy(workspace);
        return .{
            .listener = try utp_stream.Listener.init(io, .{
                .address = local,
                .timeout_ms = timeout_ms,
            }),
            .workspace = workspace,
        };
    }

    fn address(self: *const Endpoint) Io.net.IpAddress {
        if (self.server) |server| return server.socket.address;
        return self.listener.?.address;
    }

    fn accept(self: *Endpoint, io: Io) !Link {
        if (self.server) |*server|
            return .{ .tcp = try tcp_deadline.accept(io, server, duration(timeout_ms)) };
        return .{ .utp = try self.listener.?.accept(self.workspace.?) };
    }

    fn close(self: *Endpoint, io: Io) void {
        if (self.server) |*server| server.deinit(io);
        if (self.listener) |*listener| listener.deinit();
        if (self.workspace) |workspace| std.testing.allocator.destroy(workspace);
    }
};

const Leecher = struct {
    endpoint: ?*Endpoint = null,
    dial_target: ?Io.net.IpAddress = null,
    info_hash: [20]u8,
    layout: wire.Layout,
    data: []const u8,
    stash: *seed_handoff.Stash,
    table: *peer_stats.Table,
    reserved: [8]u8 = @splat(0),
    accepts: u32 = 0,
    lease_before: ?u32 = null,
    lease_after: ?u32 = null,
    available: u8 = 0,
    received: u8 = 0,
    choked: bool = true,
    connected: std.atomic.Value(bool) = .init(false),
    frame: [wire.block_bytes_max + 13]u8 = undefined,

    fn run(self: *Leecher, io: Io) !void {
        var link = try self.connect(io);
        self.accepts += 1;
        defer link.close(io);
        var channel = link.channel(io, &self.frame, self.layout);
        _ = try channel.exchange_handshake_features(.{
            .reserved = self.reserved,
            .info_hash = self.info_hash,
            .peer_id = leecher_id,
        });
        self.connected.store(true, .release);
        try channel.send(.interested);
        const complete = full_mask(self.layout.piece_count);
        while (self.available != complete) try self.track(try channel.receive());
        self.lease_before = leecher_lease(self.table, io);
        try self.await_adoption(io);
        try channel.send(.interested);
        try self.request_missing(&channel);
        while (self.received != complete) {
            const message = try channel.receive();
            try self.track(message);
            if (message == .unchoke) try self.request_missing(&channel);
        }
        self.lease_after = leecher_lease(self.table, io);
    }

    fn connect(self: *Leecher, io: Io) !Link {
        if (self.dial_target) |target|
            return .{ .tcp = try tcp_deadline.connect(io, target, duration(timeout_ms)) };
        const endpoint = self.endpoint orelse return error.TestUnexpectedResult;
        return endpoint.accept(io);
    }

    fn expect_same_lease(self: *const Leecher) !void {
        const before = self.lease_before orelse return error.TestMissingPeerLease;
        const after = self.lease_after orelse return error.TestMissingPeerLease;
        try std.testing.expectEqual(before, after);
    }

    fn track(self: *Leecher, message: wire.Message) !void {
        switch (message) {
            .bitfield => |bits| self.available |= bits[0],
            .have => |index| self.available |= piece_bit(index),
            .have_all => self.available = full_mask(self.layout.piece_count),
            .choke => self.choked = true,
            .unchoke => self.choked = false,
            .piece => |piece| try self.accept(piece),
            else => {},
        }
    }

    fn accept(self: *Leecher, piece: wire.Piece) !void {
        if (piece.piece_index >= self.layout.piece_count) return error.TestUnexpectedResult;
        const offset = piece.piece_index * piece_bytes + piece.begin_bytes;
        const expected = self.data[offset..][0..piece.block.len];
        try std.testing.expectEqualSlices(u8, expected, piece.block);
        self.received |= piece_bit(piece.piece_index);
    }

    fn request_missing(self: *Leecher, channel: *tcp.Channel) !void {
        for (0..self.layout.piece_count) |index| {
            const piece: u32 = @intCast(index);
            if (self.received & piece_bit(piece) != 0) continue;
            try channel.send(.{ .request = .{
                .piece_index = piece,
                .begin_bytes = 0,
                .length_bytes = piece_bytes,
            } });
        }
    }

    fn await_adoption(self: *Leecher, io: Io) !void {
        const finish_ms = now_ms(io) + timeout_ms;
        while (self.stash.counts(io).adopted == 0) {
            if (now_ms(io) >= finish_ms) return error.TestHandoffMissing;
            try io.sleep(.fromMilliseconds(5), .awake);
        }
    }

    fn expect_no_reconnect(self: *Leecher, io: Io) !void {
        const endpoint = self.endpoint orelse return;
        if (endpoint.server == null) return;
        const late = tcp_deadline.accept(io, &endpoint.server.?, duration(300));
        if (late) |stream| {
            stream.close(io);
            return error.TestUnexpectedReconnect;
        } else |err| try std.testing.expectEqual(error.Timeout, err);
    }
};

const RawSeed = struct {
    endpoint: *Endpoint,
    hold_until: ?*const std.atomic.Value(bool) = null,
    info_hash: [20]u8,
    layout: wire.Layout,
    data: []const u8,
    closed: bool = false,
    frame: [wire.block_bytes_max + 13]u8 = undefined,

    fn run(self: *RawSeed, io: Io) !void {
        var link = try self.endpoint.accept(io);
        defer link.close(io);
        var channel = link.channel(io, &self.frame, self.layout);
        _ = try channel.exchange_handshake_features(.{
            .info_hash = self.info_hash,
            .peer_id = seed_id,
        });
        try self.hold(io);
        const bits = [1]u8{full_mask(self.layout.piece_count)};
        try channel.send(.{ .bitfield = &bits });
        while (true) {
            const message = channel.receive() catch {
                self.closed = true;
                return;
            };
            switch (message) {
                .interested => try channel.send(.unchoke),
                .request => |request| try self.serve(&channel, request),
                else => {},
            }
        }
    }

    fn hold(self: *const RawSeed, io: Io) !void {
        const flag = self.hold_until orelse return;
        const finish_ms = now_ms(io) + timeout_ms;
        while (!flag.load(.acquire)) {
            if (now_ms(io) >= finish_ms) return error.TestLeecherMissing;
            try io.sleep(.fromMilliseconds(5), .awake);
        }
    }

    fn serve(self: *RawSeed, channel: *tcp.Channel, request: wire.Request) !void {
        const offset = request.piece_index * piece_bytes + request.begin_bytes;
        try channel.send(.{ .piece = .{
            .piece_index = request.piece_index,
            .begin_bytes = request.begin_bytes,
            .block = self.data[offset..][0..request.length_bytes],
        } });
    }
};

const V1Metadata = struct {
    nodes: [32]bencode.Node = undefined,
    files: [1]torrent_v1.File = undefined,
    paths: [1]bencode.Span = undefined,
    info: [v1_piece_count * 20 + 128]u8 = undefined,

    fn parse(self: *V1Metadata, data: []const u8) !torrent_v1.Torrent {
        var hashes: [v1_piece_count * 20]u8 = undefined;
        for (0..v1_piece_count) |piece| {
            const bytes = data[piece * piece_bytes ..][0..piece_bytes];
            std.crypto.hash.Sha1.hash(bytes, hashes[piece * 20 ..][0..20], .{});
        }
        const info = try std.fmt.bufPrint(
            &self.info,
            "d6:lengthi{d}e4:name1:x12:piece lengthi{d}e6:pieces{d}:{s}e",
            .{ data.len, piece_bytes, hashes.len, &hashes },
        );
        return torrent_v1.parse_info(info, .{
            .nodes = &self.nodes,
            .files = &self.files,
            .path_components = &self.paths,
        });
    }
};

const Downloader = struct {
    monitor: monitor_module.Monitor = .{},
    stash: *seed_handoff.Stash,
    table: *peer_stats.Table,
    table_storage: *peer_stats.Storage,
    swarm_workspace: *swarm.Workspace,
    seed_workspace: *seed.Workspace,

    fn create() !Downloader {
        const allocator = std.testing.allocator;
        const stash = try allocator.create(seed_handoff.Stash);
        errdefer allocator.destroy(stash);
        const table = try allocator.create(peer_stats.Table);
        errdefer allocator.destroy(table);
        const table_storage = try allocator.create(peer_stats.Storage);
        errdefer allocator.destroy(table_storage);
        const swarm_workspace = try allocator.create(swarm.Workspace);
        errdefer allocator.destroy(swarm_workspace);
        const seed_workspace = try allocator.create(seed.Workspace);
        stash.reset();
        in_place.assign_defaults(peer_stats.Table, table);
        in_place.assign_defaults(peer_stats.Storage, table_storage);
        table.bind(table_storage);
        var result: Downloader = .{
            .stash = stash,
            .table = table,
            .table_storage = table_storage,
            .swarm_workspace = swarm_workspace,
            .seed_workspace = seed_workspace,
        };
        try result.monitor.set_connection_limit(4);
        return result;
    }

    fn destroy(self: *Downloader) void {
        const allocator = std.testing.allocator;
        allocator.destroy(self.seed_workspace);
        allocator.destroy(self.swarm_workspace);
        allocator.destroy(self.table_storage);
        allocator.destroy(self.table);
        allocator.destroy(self.stash);
    }

    fn run_v1(
        self: *Downloader,
        io: Io,
        torrent: torrent_v1.Torrent,
        storage: files_module.Storage,
        peers: []const Io.net.IpAddress,
        case: Case,
    ) !void {
        try swarm.transfer(io, torrent, .{
            .storage = storage,
            .peers = peers,
            .peers_max = 4,
            .peer_id = downloader_id,
            .deadline_ms = now_ms(io) + timeout_ms,
            .peer_timeout_ms = 5000,
            .network = &self.monitor,
            .peer_stats = self.table,
            .handoff = self.stash,
            .transport = case.transport,
            .inbound = case.inbound,
            .holepunch = if (case.multiplexer) |mux| .{ .multiplexer = mux } else null,
        }, self.swarm_workspace);
        var options = self.seed_options();
        options.super_seeding = case.super_seeding;
        try seed.serve_existing(io, torrent, storage, .{
            .options = options,
            .peer_id = downloader_id,
            .catalog = .{},
            .handoff = self.stash,
        }, self.seed_workspace);
    }

    fn seed_options(self: *Downloader) seed.Options {
        return .{
            .address = .{ .ip4 = .loopback(0) },
            .source_path = "",
            .persistent = true,
            .connections_limit = 0,
            .peer_timeout_ms = 5000,
            .monitor = &self.monitor,
            .peer_stats = self.table,
        };
    }

    fn wait_uploaded(self: *Downloader, io: Io, data_len: usize) !void {
        const finish_ms = now_ms(io) + timeout_ms;
        while (self.monitor.snapshot().uploaded_bytes < data_len) {
            if (now_ms(io) >= finish_ms) return error.TestUploadMissing;
            try io.sleep(.fromMilliseconds(1), .awake);
        }
    }

    fn expect_continuity(self: *Downloader, io: Io, data_len: usize) !void {
        try self.wait_uploaded(io, data_len);
        const counts = self.stash.counts(io);
        try std.testing.expectEqual(@as(u32, 1), counts.stored);
        try std.testing.expectEqual(@as(u32, 1), counts.adopted);
        try std.testing.expectEqual(@as(u32, 0), counts.closed);
        const snapshot = self.monitor.snapshot();
        try std.testing.expectEqual(@as(u32, 0), snapshot.connections_accepted);
        try std.testing.expectEqual(@as(u64, data_len), snapshot.received_bytes);
        try std.testing.expectEqual(@as(u32, 2), self.table.generation);
    }
};

fn leecher_lease(table: *peer_stats.Table, io: Io) ?u32 {
    table.mutex.lockUncancelable(io);
    defer table.mutex.unlock(io);
    for (table.entries()[0..table.entries_used_max]) |entry| {
        if (!entry.used) continue;
        if (std.mem.eql(u8, &entry.info.peer_id, &leecher_id)) return entry.generation;
    }
    return null;
}

const Case = struct {
    transport: tcp.Transport = .tcp,
    inbound: ?@import("incoming_tcp.zig").Inbound = null,
    super_seeding: bool = false,
    multiplexer: ?*utp_mux.Multiplexer = null,
};

const SharedMux = struct {
    mux: *utp_mux.Multiplexer,

    fn open(io: Io) !SharedMux {
        const mux = try std.testing.allocator.create(utp_mux.Multiplexer);
        errdefer std.testing.allocator.destroy(mux);
        in_place.assign_defaults(utp_mux.Multiplexer, mux);
        try mux.start(io, .{ .address = .{ .ip4 = .loopback(0) } });
        return .{ .mux = mux };
    }

    fn close(self: *SharedMux, io: Io) void {
        self.mux.stop(io) catch {};
        std.testing.allocator.destroy(self.mux);
    }
};

const Route = struct {
    listener: *incoming_listener.Listener,
    route: incoming_listener.Route,

    fn open(io: Io, info_hash: [20]u8) !Route {
        const listener = try std.testing.allocator.create(incoming_listener.Listener);
        errdefer std.testing.allocator.destroy(listener);
        in_place.assign_defaults(incoming_listener.Listener, listener);
        _ = try listener.start(io, .{ .address = .{ .ip4 = .loopback(0) } });
        errdefer listener.stop(io);
        const route = try listener.acquire(io, .{ .handle = 1, .hashes = &.{info_hash} });
        return .{ .listener = listener, .route = route };
    }

    fn inbound(self: *const Route) @import("incoming_tcp.zig").Inbound {
        return .{
            .queue = self.route.queue,
            .ticket = self.route.ticket,
            .listen_port = self.route.address.getPort(),
        };
    }

    fn close(self: *Route, io: Io) void {
        self.listener.stop(io);
        std.testing.allocator.destroy(self.listener);
    }
};

const RouteKind = enum { outgoing, inbound, multiplexed };

fn run_v1_case(transport: tcp.Transport, kind: RouteKind, super_seeding: bool) !void {
    const io = testing_io;
    const allocator = std.testing.allocator;
    const data = try allocator.alloc(u8, v1_piece_count * piece_bytes);
    defer allocator.free(data);
    fill_pattern(data);
    var metadata: V1Metadata = .{};
    const torrent = try metadata.parse(data);
    const layout = try tcp.layout_for(torrent);
    var downloader = try Downloader.create();
    defer downloader.destroy();
    var seed_endpoint = try Endpoint.open(io, transport);
    defer seed_endpoint.close(io);
    var leecher_endpoint = try Endpoint.open(io, transport);
    defer leecher_endpoint.close(io);
    var route: ?Route = if (kind == .inbound) try Route.open(io, torrent.info_hash) else null;
    defer if (route) |*active| active.close(io);
    var shared: ?SharedMux = if (kind == .multiplexed) try SharedMux.open(io) else null;
    defer if (shared) |*active| active.close(io);
    var source: RawSeed = .{
        .endpoint = &seed_endpoint,
        .info_hash = torrent.info_hash,
        .layout = layout,
        .data = data,
    };
    var leecher: Leecher = .{
        .endpoint = if (kind != .inbound) &leecher_endpoint else null,
        .dial_target = if (route) |active| active.route.address else null,
        .info_hash = torrent.info_hash,
        .layout = layout,
        .data = data,
        .stash = downloader.stash,
        .table = downloader.table,
    };
    source.hold_until = &leecher.connected;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "data", .{ .read = true });
    defer file.close(io);
    const both = [_]Io.net.IpAddress{ seed_endpoint.address(), leecher_endpoint.address() };
    const peers: []const Io.net.IpAddress = if (kind == .inbound) both[0..1] else &both;
    var seed_task = try io.concurrent(RawSeed.run, .{ &source, io });
    defer _ = seed_task.cancel(io) catch {};
    var leecher_task = try io.concurrent(Leecher.run, .{ &leecher, io });
    defer _ = leecher_task.cancel(io) catch {};
    var downloader_task = try io.concurrent(Downloader.run_v1, .{
        &downloader,
        io,
        torrent,
        files_module.Storage{ .single = file },
        peers,
        Case{
            .transport = transport,
            .inbound = if (route) |*active| active.inbound() else null,
            .super_seeding = super_seeding,
            .multiplexer = if (shared) |active| active.mux else null,
        },
    });
    defer _ = downloader_task.cancel(io) catch {};
    try leecher_task.await(io);
    try seed_task.await(io);
    try leecher.expect_no_reconnect(io);
    try std.testing.expect(source.closed);
    try std.testing.expectEqual(@as(u32, 1), leecher.accepts);
    try leecher.expect_same_lease();
    try downloader.expect_continuity(io, data.len);
}

test "seed handoff v1: a leecher stays connected across auto-seed and keeps receiving data" {
    try run_v1_case(.tcp, .outgoing, false);
}

test "seed handoff v1: an inbound TCP leecher on the shared route survives the auto-seed" {
    try run_v1_case(.tcp, .inbound, false);
}

test "seed handoff v1: a uTP leecher keeps its stream across the auto-seed" {
    try run_v1_case(.utp, .outgoing, false);
}

test "seed handoff v1: a uTP stream on the shared multiplexer outlives the swarm" {
    try run_v1_case(.utp, .multiplexed, false);
}

test "seed handoff v1: a super-seed adopts the leecher instead of closing it" {
    try run_v1_case(.tcp, .outgoing, true);
}

const EngineCase = struct {
    engine: *engine_module.Engine,
    table: *peer_stats.Table,
    table_storage: *peer_stats.Storage,
    temporary: std.testing.TmpDir,
    parent: [files_module.path_bytes_max]u8 = undefined,
    parent_len: usize = 0,
    torrent_bytes: [v1_piece_count * 20 + 160]u8 = undefined,

    fn init(self: *EngineCase) !void {
        const allocator = std.testing.allocator;
        self.temporary = std.testing.tmpDir(.{});
        errdefer self.temporary.cleanup();
        self.table = try allocator.create(peer_stats.Table);
        errdefer allocator.destroy(self.table);
        self.table_storage = try allocator.create(peer_stats.Storage);
        errdefer allocator.destroy(self.table_storage);
        in_place.assign_defaults(peer_stats.Table, self.table);
        in_place.assign_defaults(peer_stats.Storage, self.table_storage);
        self.table.bind(self.table_storage);
        self.engine = try allocator.create(engine_module.Engine);
        errdefer allocator.destroy(self.engine);
        self.engine.prepare();
        try self.engine.init_with_options(.{});
        errdefer self.engine.deinit();
        var settings = self.engine.session_settings();
        settings.encryption = .{};
        settings.allow_multiple_connections_per_ip = true;
        try self.engine.apply_settings(settings);
        self.parent_len = try self.temporary.dir.realPath(testing_io, &self.parent);
    }

    fn deinit(self: *EngineCase) void {
        self.engine.deinit();
        std.testing.allocator.destroy(self.engine);
        std.testing.allocator.destroy(self.table_storage);
        std.testing.allocator.destroy(self.table);
        self.temporary.cleanup();
    }

    fn stash(self: *EngineCase, handle: u32) !*seed_handoff.Stash {
        for (self.engine.slots) |*slot| {
            if (slot.handle == handle) return &slot.auto_seed_workspace().handoff;
        }
        return error.TestUnexpectedResult;
    }

    fn wait_seeding(self: *EngineCase, handle: u32) !void {
        for (0..timeout_ms) |_| {
            const snapshot = try self.engine.snapshot(handle);
            if (snapshot.state == .failed) return error.UnexpectedTransferFailure;
            if (snapshot.progress.phase == .seeding) return;
            try testing_io.sleep(.fromMilliseconds(1), .awake);
        }
        return error.Timeout;
    }
};

const LeecherOrigin = enum { magnet, application };

test "seed handoff engine: a leecher keeps its connection across the Engine auto-seed" {
    try keep_leecher(.magnet);
}

test "seed handoff engine: a leecher added by hand is not called again by the auto-seed" {
    try keep_leecher(.application);
}

fn name_peers(output: []u8, info_hash: [20]u8, ports: []const u16) ![]const u8 {
    var writer: Io.Writer = .fixed(output);
    try writer.print("magnet:?xt=urn:btih:{s}", .{std.fmt.bytesToHex(&info_hash, .lower)});
    for (ports) |port| try writer.print("&x.pe=127.0.0.1:{d}", .{port});
    return writer.buffered();
}

fn keep_leecher(origin: LeecherOrigin) !void {
    const io = testing_io;
    const allocator = std.testing.allocator;
    const data = try allocator.alloc(u8, v1_piece_count * piece_bytes);
    defer allocator.free(data);
    fill_pattern(data);
    var metadata: V1Metadata = .{};
    const torrent = try metadata.parse(data);
    const layout = try tcp.layout_for(torrent);
    var case: EngineCase = undefined;
    try case.init();
    defer case.deinit();
    var seed_endpoint = try Endpoint.open(io, .tcp);
    defer seed_endpoint.close(io);
    var leecher_endpoint = try Endpoint.open(io, .tcp);
    defer leecher_endpoint.close(io);
    var source: RawSeed = .{
        .endpoint = &seed_endpoint,
        .info_hash = torrent.info_hash,
        .layout = layout,
        .data = data,
    };
    const info = try torrent.info_bytes();
    const torrent_bytes = try std.fmt.bufPrint(&case.torrent_bytes, "d4:info{s}e", .{info});
    var uri: [256]u8 = undefined;
    const ports = [_]u16{ seed_endpoint.address().getPort(), leecher_endpoint.address().getPort() };
    const named = if (origin == .magnet) ports[0..] else ports[0..1];
    const magnet = try name_peers(&uri, torrent.info_hash, named);
    var path: [files_module.path_bytes_max]u8 = undefined;
    const output = try std.fmt.bufPrint(&path, "{s}/out", .{case.parent[0..case.parent_len]});
    var leecher: Leecher = .{
        .endpoint = &leecher_endpoint,
        .info_hash = torrent.info_hash,
        .layout = layout,
        .data = data,
        .stash = undefined,
        .table = case.table,
    };
    source.hold_until = &leecher.connected;
    var seed_task = try io.concurrent(RawSeed.run, .{ &source, io });
    defer _ = seed_task.cancel(io) catch {};
    const handle = try case.engine.start(.{
        .magnet = magnet,
        .torrent = torrent_bytes,
        .output_path = output,
        .seed_after_download = .{},
    });
    leecher.stash = try case.stash(handle);
    if (origin == .application)
        _ = try case.engine.connect_peer(handle, leecher_endpoint.address());
    var leecher_task = try io.concurrent(Leecher.run, .{ &leecher, io });
    defer _ = leecher_task.cancel(io) catch {};
    leecher_task.await(io) catch |err| {
        std.debug.print("leecher {s}, available {b}, received {b}, adopted {d}\n", .{
            @errorName(err),
            leecher.available,
            leecher.received,
            leecher.stash.counts(io).adopted,
        });
        return err;
    };
    try case.wait_seeding(handle);
    try leecher.expect_no_reconnect(io);
    try std.testing.expectEqual(@as(u32, 1), leecher.accepts);
    try std.testing.expectEqual(full_mask(v1_piece_count), leecher.received);
    const counts = (try case.stash(handle)).counts(io);
    try std.testing.expect(counts.adopted >= 1);
    try case.engine.remove(handle);
    try seed_task.await(io);
}

const V2Metadata = struct {
    source: [512]u8 = undefined,
    nodes: [64]bencode.Node = undefined,
    files: [2]torrent_v2.File = undefined,
    paths: [2]bencode.Span = undefined,

    fn parse(self: *V2Metadata, data: []const u8) !torrent_v2.Torrent {
        var writer: Io.Writer = .fixed(&self.source);
        try writer.writeAll("d4:infod9:file treed1:ad0:d6:lengthi16384e11:pieces root32:");
        try writer.writeAll(&(try merkle.root(data[0..piece_bytes])));
        try writer.writeAll("ee1:bd0:d6:lengthi16384e11:pieces root32:");
        try writer.writeAll(&(try merkle.root(data[piece_bytes..][0..piece_bytes])));
        try writer.writeAll("eee12:meta versioni2e4:name5:suite12:piece lengthi16384e");
        try writer.writeAll("e12:piece layersdee");
        return torrent_v2.parse(writer.buffered(), .{
            .nodes = &self.nodes,
            .files = &self.files,
            .path_components = &self.paths,
        });
    }
};

const V2Source = struct {
    monitor: monitor_module.Monitor = .{},
    workspace: *v2_seed.Workspace,
    root: [files_module.path_bytes_max]u8 = undefined,
    root_len: usize = 0,

    fn prepare(
        self: *V2Source,
        io: Io,
        dir: Io.Dir,
        torrent: torrent_v2.Torrent,
        data: []const u8,
    ) !void {
        var parent: [files_module.path_bytes_max]u8 = undefined;
        const length = try dir.realPath(io, &parent);
        const root = try std.fmt.bufPrint(&self.root, "{s}/source", .{parent[0..length]});
        self.root_len = root.len;
        const workspace = &self.workspace.storage;
        const storage = try storage_v2.open(io, torrent, .{ .path = root }, workspace);
        defer storage.close(io);
        try storage.write(io, data, 0);
    }

    fn run(self: *V2Source, io: Io, torrent: torrent_v2.Torrent) !void {
        try v2_seed.serve_with_workspace(io, torrent, .{
            .address = .{ .ip4 = .loopback(0) },
            .source_path = self.root[0..self.root_len],
            .persistent = true,
            .connections_limit = 0,
            .peer_timeout_ms = 5000,
            .monitor = &self.monitor,
        }, self.workspace);
    }

    fn address(self: *V2Source, io: Io) !Io.net.IpAddress {
        const finish_ms = now_ms(io) + timeout_ms;
        while (now_ms(io) < finish_ms) {
            if (self.monitor.snapshot().bound_address) |bound| return bound;
            try io.sleep(.fromMilliseconds(2), .awake);
        }
        return error.TestSeedNotListening;
    }
};

fn await_connected(io: Io, connected: *const std.atomic.Value(bool)) !void {
    const finish_ms = now_ms(io) + timeout_ms;
    while (!connected.load(.acquire)) {
        if (now_ms(io) >= finish_ms) return error.TestLeecherMissing;
        try io.sleep(.fromMilliseconds(5), .awake);
    }
}

const V2Downloader = struct {
    base: Downloader,
    scratch: *v2_download.Workspace,
    seed_workspace: *v2_seed.Workspace,
    live: *stream_module.Live,
    live_inboxes: *stream_module.InboxRecords,
    output: [files_module.path_bytes_max]u8 = undefined,
    output_len: usize = 0,

    fn create() !V2Downloader {
        const allocator = std.testing.allocator;
        var base = try Downloader.create();
        errdefer base.destroy();
        const scratch = try allocator.create(v2_download.Workspace);
        errdefer allocator.destroy(scratch);
        const seed_workspace = try allocator.create(v2_seed.Workspace);
        errdefer allocator.destroy(seed_workspace);
        const live_inboxes = try allocator.create(stream_module.InboxRecords);
        errdefer allocator.destroy(live_inboxes);
        const live = try allocator.create(stream_module.Live);
        in_place.assign_defaults(stream_module.Live, live);
        live.bind_inboxes(live_inboxes);
        return .{
            .base = base,
            .scratch = scratch,
            .seed_workspace = seed_workspace,
            .live = live,
            .live_inboxes = live_inboxes,
        };
    }

    fn destroy(self: *V2Downloader) void {
        const allocator = std.testing.allocator;
        if (self.live.storage_ready.load(.acquire)) self.live.storage.close(testing_io);
        allocator.destroy(self.live);
        allocator.destroy(self.live_inboxes);
        allocator.destroy(self.seed_workspace);
        allocator.destroy(self.scratch);
        self.base.destroy();
    }

    fn run(
        self: *V2Downloader,
        io: Io,
        torrent: torrent_v2.Torrent,
        source: Io.net.IpAddress,
    ) !void {
        try v2_download.fetch(io, torrent, .{
            .address = source,
            .output_path = self.output[0..self.output_len],
            .timeout_ms = timeout_ms,
            .peer_timeout_ms = 5000,
            .peer_id = downloader_id,
            .peers_max = 4,
            .live = self.live,
            .network = &self.base.monitor,
            .peer_stats = self.base.table,
            .handoff = self.base.stash,
        }, self.scratch);
        try v2_seed.serve_existing(io, torrent, self.live.storage, .{
            .options = self.base.seed_options(),
            .peer_id = downloader_id,
            .catalog = .{},
            .discovery_info_hash = torrent.info_hash[0..20].*,
            .handoff = self.base.stash,
        }, self.seed_workspace);
    }
};

test "seed handoff v2: a leecher stays connected across auto-seed and keeps receiving data" {
    const io = testing_io;
    var data: [v2_piece_count * piece_bytes]u8 = undefined;
    fill_pattern(&data);
    var metadata: V2Metadata = .{};
    const torrent = try metadata.parse(&data);
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var source: V2Source = .{ .workspace = try std.testing.allocator.create(v2_seed.Workspace) };
    defer std.testing.allocator.destroy(source.workspace);
    try source.prepare(io, temporary.dir, torrent, &data);
    var source_task = try io.concurrent(V2Source.run, .{ &source, io, torrent });
    defer _ = source_task.cancel(io) catch {};
    const source_address = try source.address(io);
    var downloader = try V2Downloader.create();
    defer downloader.destroy();
    var parent: [files_module.path_bytes_max]u8 = undefined;
    const parent_len = try temporary.dir.realPath(io, &parent);
    const output = try std.fmt.bufPrint(&downloader.output, "{s}/out", .{parent[0..parent_len]});
    downloader.output_len = output.len;
    var leecher_endpoint = try Endpoint.open(io, .tcp);
    defer leecher_endpoint.close(io);
    var leecher: Leecher = .{
        .endpoint = &leecher_endpoint,
        .info_hash = torrent.info_hash[0..20].*,
        .layout = .{
            .piece_count = v2_piece_count,
            .piece_length_bytes = piece_bytes,
            .last_piece_length_bytes = piece_bytes,
        },
        .data = &data,
        .stash = downloader.base.stash,
        .table = downloader.base.table,
        .reserved = .{ 0, 0, 0, 0, 0, 0, 0, 0x10 },
    };
    var leecher_task = try io.concurrent(Leecher.run, .{ &leecher, io });
    defer _ = leecher_task.cancel(io) catch {};
    var downloader_task = try io.concurrent(V2Downloader.run, .{
        &downloader,
        io,
        torrent,
        leecher_endpoint.address(),
    });
    defer _ = downloader_task.cancel(io) catch {};
    try await_connected(io, &leecher.connected);
    try downloader.live.peers.push(io, source_address);
    leecher_task.await(io) catch |err| {
        std.debug.print("leecher failed: {s}\n", .{@errorName(err)});
        return err;
    };
    try leecher.expect_no_reconnect(io);
    try std.testing.expectEqual(@as(u32, 1), leecher.accepts);
    try leecher.expect_same_lease();
    try downloader.base.expect_continuity(io, data.len);
}

test {
    _ = seed_handoff;
}
