const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const trust_bundle = @import("../crypto/trust_bundle.zig");
const Io = std.Io;
const bencode = @import("../bencode.zig");
const torrent_module = @import("../torrent/metainfo_v2.zig");
const tiers = @import("../tracker/tiers.zig");
const lifecycle = @import("../tracker/download_lifecycle.zig");
const discovery = @import("discovery.zig");
const discovery_work = @import("v2_discovery_work.zig");
const download = @import("v2_download.zig");
const incoming_seed = @import("incoming_seed.zig");
const seed = @import("seed.zig");
const progress_module = @import("progress.zig");
const monitor_module = @import("seed_monitor.zig");
const v2_magnet = @import("v2_magnet.zig");

pub const Config = struct {
    incoming: *incoming_seed.Manager,
    global_progress: *progress_module.Progress,
    monitor: *monitor_module.Monitor,
    tls_root_der: []const u8 = &.{},
    tracker_timeout_ms: u32 = 3000,
    tracker_policy: seed.TrackerPolicy = .{},
    tracker_tuning: @import("download.zig").TrackerTuning = .{},
    peer_fingerprint: @import("../peer/peer_id.zig").Fingerprint = .{},
    alert_sink: ?*const @import("alerts.zig").Sink = null,
    apply_ip_filter_to_trackers: bool = true,
    tracker_entropy: ?[32]u8 = null,
};

pub const Buffers = struct {
    nodes: []bencode.Node,
    sources: *discovery.Workspace,
    tracking: *lifecycle.Workspace,
    transfer: *download.Workspace,
    mirror_sources: ?*discovery.Workspace = null,
    mirror_tracking: ?*lifecycle.Workspace = null,
    trackers: ?*@import("swarm.zig").TrackerExchange = null,
};

pub fn run(
    io: Io,
    torrent: torrent_module.Torrent,
    options: download.Options,
    config: Config,
    buffers: Buffers,
) !void {
    try validate(torrent, options, config, buffers);
    const address = config.incoming.bound_address orelse return error.StorageNotReady;
    var catalog = try tiers.Catalog.init_v2(torrent, buffers.nodes);
    catalog.shuffle(config.tracker_entropy orelse v2_magnet.random_entropy(io));
    var source = try discovery.Source.init_catalog(catalog, buffers.sources, config.tls_root_der);
    defer source.deinit(io);
    if (options.live) |live| {
        source.peer_inbox = &live.peers;
        source.wait_for_peers = live.keep_discovering;
    }
    var identity: [24]u8 = undefined;
    io.random(&identity);
    identity[0..20].* = seed.session_peer_id(io, config.peer_fingerprint);
    const context: discovery.Context = .{
        .info_hash = torrent.info_hash[0..20].*,
        .peer_id = identity[0..20].*,
        .key = std.mem.readInt(u32, identity[20..24], .big),
        .listening_port = address.getPort(),
        .listening_address = address,
        .deadline_ms = try @import("transfer_deadline.zig").finish_ms(.{
            .now_ms = Io.Clock.awake.now(io).toMilliseconds(),
            .timeout_ms = options.timeout_ms,
        }),
        .operation_timeout_ms = config.tracker_timeout_ms,
        .left_bytes = torrent.length_bytes,
    };
    in_place.assign_defaults(@TypeOf(buffers.tracking.*), buffers.tracking);
    var tracking = service(io, torrent, context, options, config, buffers.tracking);
    source.tracking = &tracking;
    defer tracking.stop();
    if (buffers.trackers) |book| if (!torrent.private_torrent) {
        book.reset();
        book.allow_local_hosts(!config.tracker_policy.network.limits.ssrf_mitigation);
        source.tracker_exchange = book;
    };
    var mirrored: discovery_work.Swarm = .{};
    defer mirrored.stop(io);
    try mirror_swarm(&mirrored, &source, torrent, context, buffers);
    var work: discovery_work.Work = .{
        .source = &source,
        .context = context,
        .tracker_mask = 0,
        .replay_required = false,
        .announce_initial = true,
        .mirrored = if (mirrored.active) &mirrored else null,
    };
    defer work.stop(io);
    var effective = options;
    effective.tracker_exchange = source.tracker_exchange;
    effective.pex_nodes = buffers.nodes;
    effective.work = &work;
    effective.peer_id = context.peer_id;
    effective.discovery_info_hash = context.info_hash;
    if (effective.priority_address == null)
        effective.priority_address = try @import("download.zig").priority_address(io, .{
            .external = config.tracker_policy.external_address,
            .listen = address,
        });
    effective.global_progress = config.global_progress;
    config.global_progress.metadata(torrent.length_bytes, torrent.piece_count);
    config.global_progress.verifying();
    return work.finish_cached(io, download.fetch(io, torrent, effective, buffers.transfer));
}

fn mirror_swarm(
    mirrored: *discovery_work.Swarm,
    source: *const discovery.Source,
    torrent: torrent_module.Torrent,
    context: discovery.Context,
    buffers: Buffers,
) !void {
    const hash = v2_magnet.mirror_info_hash(torrent, context.info_hash) orelse return;
    const sources = buffers.mirror_sources orelse return;
    const tracking = buffers.mirror_tracking orelse return;
    var mirrored_context = context;
    mirrored_context.info_hash = hash;
    try mirrored.mirror(source, mirrored_context, .{ .sources = sources, .tracking = tracking });
}

fn service(
    io: Io,
    torrent: torrent_module.Torrent,
    context: discovery.Context,
    options: download.Options,
    config: Config,
    workspace: *lifecycle.Workspace,
) lifecycle.Service {
    return .{
        .io = io,
        .workspace = workspace,
        .peer_inbox = if (options.live) |live| &live.peers else null,
        .tls_root_der = config.tls_root_der,
        .progress = config.global_progress,
        .accounting = .{ .known = torrent.length_bytes },
        .monitor = &config.monitor.tracker,
        .received_bytes = &config.monitor.received_bytes,
        .uploaded_bytes = &config.monitor.uploaded_bytes,
        .info_hash = context.info_hash,
        .peer_id = context.peer_id,
        .key = context.key,
        .deadline_ms = context.deadline_ms,
        .policy_deadline_ms = &options.policy.?.deadline_ms,
        .timeout_ms = config.tracker_tuning.completion_ms(config.tracker_timeout_ms),
        .dns_policy = config.tracker_policy.dns_policy,
        .external_address = config.tracker_policy.external_address,
        .fanout = config.tracker_policy.fanout,
        .scrape_interval_ms = config.tracker_policy.scrape_interval_ms,
        .alert_sink = config.alert_sink,
        .num_want = config.tracker_tuning.num_want,
        .announce_interval_s_min = config.tracker_tuning.announce_interval_s_min,
        .stop_timeout_ms = config.tracker_tuning.stop_timeout_ms,
        .announce_port = config.tracker_tuning.announce_port,
        .udp_timing = config.tracker_tuning.udp_timing,
        .backoff_pct = config.tracker_tuning.backoff_pct,
        .listen_port = context.listening_port orelse 0,
        .ip_filter = if (config.apply_ip_filter_to_trackers) options.peer_filter else null,
        .private = torrent.private_torrent,
    };
}

fn validate(
    torrent: torrent_module.Torrent,
    options: download.Options,
    config: Config,
    buffers: Buffers,
) !void {
    if (options.policy == null or options.incoming_seed != config.incoming)
        return error.InvalidSeedOptions;
    if (options.timeout_ms == 0 or config.tracker_timeout_ms == 0 or
        config.tracker_timeout_ms > 60000) return error.InvalidTimeout;
    if (config.tls_root_der.len > trust_bundle.bytes_max) return error.InputTooLarge;
    const manager = config.incoming.config orelse return error.InvalidSeedOptions;
    if (torrent.private_torrent and manager.dht_bootstrap != null)
        return error.PrivateTorrentDhtForbidden;
    if (manager.dht_bootstrap) |bootstrap| {
        try @import("../dht/message.zig").validate_address(bootstrap);
        if (config.incoming.bound_address) |listener| {
            if (std.meta.activeTag(bootstrap) != std.meta.activeTag(listener))
                return error.AddressFamilyUnsupported;
        }
    }
    const outputs = [_][]const u8{
        std.mem.sliceAsBytes(buffers.nodes), std.mem.asBytes(buffers.sources),
        std.mem.asBytes(buffers.tracking),   std.mem.asBytes(buffers.transfer),
    };
    const protected = [_][]const u8{
        torrent.source,                                std.mem.sliceAsBytes(torrent.files),
        std.mem.sliceAsBytes(torrent.path_components), config.tls_root_der,
        std.mem.asBytes(config.incoming),              std.mem.asBytes(config.global_progress),
        std.mem.asBytes(config.monitor),               std.mem.asBytes(options.policy.?),
    };
    if (config.incoming.config) |manager_config| {
        for (outputs) |output| {
            if (overlaps(output, std.mem.asBytes(manager_config.workspace)) or
                overlaps(output, std.mem.asBytes(manager_config.live)))
                return error.OverlappingBuffers;
        }
    }
    for (outputs, 0..) |output, index| {
        for (outputs[index + 1 ..]) |other|
            if (overlaps(output, other)) return error.OverlappingBuffers;
        for (protected) |input|
            if (overlaps(output, input)) return error.OverlappingBuffers;
    }
}

fn overlaps(left: []const u8, right: []const u8) bool {
    if (left.len == 0 or right.len == 0) return false;
    const first = @intFromPtr(left.ptr);
    const second = @intFromPtr(right.ptr);
    return if (first <= second) second - first < left.len else first - second < right.len;
}

const Test = struct {
    workspace: *@import("v2_magnet.zig").Workspace = undefined,
    seed_workspace: *@import("auto_seed.zig").Workspace = undefined,
    live: @import("stream.zig").Live = .{},
    controller: @import("file_policy.zig").Controller = .{},
    controller_streams: @import("file_policy.zig").StreamStorage = undefined,
    monitor: monitor_module.Monitor = .{},
    progress: progress_module.Progress = .{},
    global_progress: progress_module.Progress = .{},
    manager: incoming_seed.Manager = .{},

    fn init(self: *Test) !void {
        self.controller.attach_streams(&self.controller_streams);
        self.workspace = try std.testing.allocator.create(@import("v2_magnet.zig").Workspace);
        errdefer std.testing.allocator.destroy(self.workspace);
        self.seed_workspace = try std.testing.allocator.create(@import("auto_seed.zig").Workspace);
        errdefer std.testing.allocator.destroy(self.seed_workspace);
        self.manager = try incoming_seed.Manager.init(.{
            .live = &self.live,
            .controller = &self.controller,
            .monitor = &self.monitor,
            .workspace = self.seed_workspace,
        });
    }

    fn deinit(self: *Test) void {
        self.manager.stop(testing_io) catch {};
        self.live.close(testing_io);
        std.testing.allocator.destroy(self.seed_workspace);
        std.testing.allocator.destroy(self.workspace);
    }

    fn config(self: *Test) Config {
        return .{
            .incoming = &self.manager,
            .global_progress = &self.global_progress,
            .monitor = &self.monitor,
            .tracker_timeout_ms = 1000,
        };
    }

    fn buffers(self: *Test) Buffers {
        return .{
            .nodes = &self.workspace.resolver.metadata.nodes,
            .sources = &self.workspace.sources,
            .tracking = &self.workspace.tracking,
            .transfer = &self.workspace.transfer,
            .mirror_sources = &self.workspace.mirror_sources,
            .mirror_tracking = &self.workspace.mirror_tracking,
            .trackers = &self.workspace.trackers,
        };
    }

    fn options(self: *Test, output_path: []const u8) download.Options {
        return .{
            .incoming_seed = &self.manager,
            .global_progress = &self.global_progress,
            .policy = &self.controller,
            .address = .{ .ip4 = .loopback(1) },
            .output_path = output_path,
            .timeout_ms = 3000,
            .selected_files = 0,
            .live = &self.live,
            .progress = &self.progress,
            .network = &self.monitor,
        };
    }

    fn torrent(self: *Test, address: Io.net.IpAddress) !torrent_module.Torrent {
        const merkle = @import("../torrent/merkle.zig");
        var url: [128]u8 = undefined;
        const announce = try std.fmt.bufPrint(
            &url,
            "udp://127.0.0.1:{d}/direct",
            .{address.getPort()},
        );
        var writer: Io.Writer = .fixed(&self.workspace.resolver.source);
        try writer.print("d8:announce{d}:", .{announce.len});
        try writer.writeAll(announce);
        try writer.writeAll("4:infod9:file treed1:ad0:d6:lengthi3e11:pieces root32:");
        try writer.writeAll(&(try merkle.root("abc")));
        try writer.writeAll("ee1:bd0:d6:lengthi2e11:pieces root32:");
        try writer.writeAll(&(try merkle.root("de")));
        try writer.writeAll("eee12:meta versioni2e4:name4:data12:piece lengthi16384ee");
        try writer.writeAll("12:piece layersdee");
        return torrent_module.parse(writer.buffered(), .{
            .nodes = &self.workspace.resolver.metadata.nodes,
            .files = &self.workspace.resolver.files,
            .path_components = &self.workspace.resolver.paths,
        });
    }
};

const Tracker = struct {
    socket: Io.net.Socket,
    expected_port: u16,
    info_hash: [20]u8,
    announces: std.atomic.Value(u32) = .init(0),

    fn serve(self: *Tracker, io: Io) !void {
        errdefer std.debug.print(
            "direct tracker fixture failed: announces={d}\n",
            .{self.announces.load(.acquire)},
        );
        var bytes: [512]u8 = undefined;
        for (0..8) |_| {
            const request = try self.socket.receiveTimeout(io, &bytes, test_timeout(4000));
            if (request.data.len == 16) {
                try std.testing.expectEqual(
                    @as(u64, 0x41727101980),
                    std.mem.readInt(u64, request.data[0..8], .big),
                );
                var response: [16]u8 = @splat(0);
                @memcpy(response[4..8], request.data[12..16]);
                std.mem.writeInt(u64, response[8..16], 1234, .big);
                try self.socket.send(io, &request.from, &response);
                continue;
            }
            try std.testing.expectEqual(@as(usize, 108), request.data.len);
            try std.testing.expectEqualSlices(u8, &self.info_hash, request.data[16..36]);
            try std.testing.expectEqual(
                @as(u16, self.expected_port),
                std.mem.readInt(u16, request.data[96..98], .big),
            );
            try std.testing.expectEqual(
                @as(u64, 5),
                std.mem.readInt(u64, request.data[64..72], .big),
            );
            const event = std.mem.readInt(u32, request.data[80..84], .big);
            try std.testing.expect(event != 1);
            const previous = self.announces.load(.monotonic);
            try std.testing.expectEqual(
                @as(u32, if (previous == 0) 2 else if (event == 3) 3 else 0),
                event,
            );
            var response: [20]u8 = @splat(0);
            std.mem.writeInt(u32, response[0..4], 1, .big);
            @memcpy(response[4..8], request.data[12..16]);
            std.mem.writeInt(u32, response[8..12], 1, .big);
            try self.socket.send(io, &request.from, &response);
            self.announces.store(previous + 1, .release);
            if (event == 3) return;
        }
        return error.TestPacketCapacity;
    }
};

fn test_timeout(timeout_ms: u32) Io.Timeout {
    return .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(timeout_ms) } };
}

fn wait_announces(io: Io, tracker: *Tracker, count: u32) !void {
    const finish = Io.Clock.awake.now(io).toMilliseconds() + 3000;
    while (tracker.announces.load(.acquire) < count) {
        if (Io.Clock.awake.now(io).toMilliseconds() >= finish) return error.Timeout;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
}

test "direct v2 discovery: empty selection keeps the real listener and global left until stop" {
    const io = testing_io;
    var fixture: Test = .{};
    try fixture.init();
    defer fixture.deinit();
    const bound = try fixture.manager.ensure_bound(io);
    var tracker: Tracker = .{
        .socket = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).bind(
            io,
            .{ .mode = .dgram, .protocol = .udp },
        ),
        .expected_port = bound.getPort(),
        .info_hash = undefined,
    };
    defer tracker.socket.close(io);
    const torrent = try fixture.torrent(tracker.socket.address);
    tracker.info_hash = torrent.info_hash[0..20].*;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    defer fixture.live.close(io);
    defer fixture.manager.stop(io) catch {};
    var parent: [4096]u8 = undefined;
    var path: [4096]u8 = undefined;
    const length = try temporary.dir.realPath(io, &parent);
    const output = try std.fmt.bufPrint(&path, "{s}/output", .{parent[0..length]});
    var remote = try io.concurrent(Tracker.serve, .{ &tracker, io });
    defer _ = remote.cancel(io) catch {};
    var transfer = try io.concurrent(run, .{
        io, torrent, fixture.options(output), fixture.config(), fixture.buffers(),
    });
    defer _ = cancel_transfer(io, &transfer, &fixture.controller) catch {};
    try wait_announces(io, &tracker, 2);
    const policy = fixture.controller.snapshot(io);
    try std.testing.expectEqual(@as(u64, 0), policy.counters.target_bytes);
    try std.testing.expectEqual(@as(u64, 1), policy.completed_generation);
    try std.testing.expectEqual(@as(u64, 5), fixture.global_progress.snapshot().total_bytes);
    try std.testing.expectEqual(@as(u64, 0), fixture.global_progress.snapshot().verified_bytes);
    try std.testing.expectError(
        error.Canceled,
        cancel_transfer(io, &transfer, &fixture.controller),
    );
    try remote.await(io);
    try std.testing.expect(tracker.announces.load(.acquire) >= 3);
    try std.testing.expectEqual(@as(u32, 0), fixture.monitor.snapshot().tracker.failures);
}

test "direct v2 discovery: private DHT and overlapping storage reject before publication" {
    var fixture: Test = .{};
    try fixture.init();
    defer fixture.deinit();
    var torrent = try fixture.torrent(.{ .ip4 = .loopback(1) });
    const config = fixture.config();
    fixture.manager.config.?.dht_bootstrap = .{ .ip4 = .loopback(1) };
    torrent.private_torrent = true;
    try std.testing.expectError(
        error.PrivateTorrentDhtForbidden,
        validate(torrent, fixture.options("unused"), config, fixture.buffers()),
    );
    torrent.private_torrent = false;
    var buffers = fixture.buffers();
    buffers.nodes = @as([*]bencode.Node, @ptrCast(@alignCast(
        &fixture.workspace.sources,
    )))[0..1];
    try std.testing.expectError(
        error.OverlappingBuffers,
        validate(torrent, fixture.options("unused"), config, buffers),
    );
    try std.testing.expect(fixture.manager.server == null);
    try std.testing.expect(!fixture.monitor.snapshot().listening);
}

const DhtRemote = struct {
    socket: Io.net.Socket,
    info_hash: [20]u8,
    node_id: [20]u8,
    port: u16,

    fn serve(self: DhtRemote, io: Io) !void {
        const message = @import("../dht/message.zig");
        var packet: [512]u8 = undefined;
        var nodes: [128]bencode.Node = undefined;
        const lookup = try self.socket.receiveTimeout(io, &packet, test_timeout(3000));
        const parsed = try message.envelope(lookup.data, &nodes);
        const arguments = parsed.tree.get(parsed.tree.root_index, "a") orelse
            return error.MissingArguments;
        try std.testing.expectEqualSlices(
            u8,
            &self.info_hash,
            try dht_text(parsed.tree, arguments, "info_hash"),
        );
        try std.testing.expectEqualSlices(
            u8,
            &self.node_id,
            try dht_text(parsed.tree, arguments, "id"),
        );
        var output: [256]u8 = undefined;
        var writer: Io.Writer = .fixed(&output);
        try writer.writeAll("d1:rd2:id20:abcdefghijklmnopqrst5:nodes0:5:token4:teste1:t4:");
        try writer.writeAll(parsed.transaction);
        try writer.writeAll("1:y1:re");
        try self.socket.send(io, &lookup.from, writer.buffered());
        const announce = try self.socket.receiveTimeout(io, &packet, test_timeout(3000));
        const query = try message.envelope(announce.data, &nodes);
        try std.testing.expect(lookup.from.eql(&announce.from));
        try std.testing.expectEqualStrings(
            "announce_peer",
            try dht_text(query.tree, query.tree.root_index, "q"),
        );
        const entry = query.tree.get(query.tree.root_index, "a") orelse
            return error.MissingArguments;
        try std.testing.expectEqualSlices(
            u8,
            &self.info_hash,
            try dht_text(query.tree, entry, "info_hash"),
        );
        try std.testing.expectEqualStrings("test", try dht_text(query.tree, entry, "token"));
        const port_index = query.tree.get(entry, "port") orelse return error.InvalidPort;
        const port = query.tree.get_node(port_index) orelse return error.InvalidPort;
        if (port.data != .integer) return error.InvalidPort;
        try std.testing.expectEqual(@as(i64, self.port), port.data.integer);
        try std.testing.expect(query.tree.get(entry, "implied_port") == null);
        writer = .fixed(&output);
        try writer.writeAll("d1:rd2:id20:abcdefghijklmnopqrste1:t4:");
        try writer.writeAll(query.transaction);
        try writer.writeAll("1:y1:re");
        try self.socket.send(io, &announce.from, writer.buffered());
    }
};

fn dht_text(tree: bencode.Tree, parent: bencode.NodeIndex, key: []const u8) ![]const u8 {
    const index = tree.get(parent, key) orelse return error.MissingDhtArgument;
    const node = tree.get_node(index) orelse return error.InvalidDhtArgument;
    if (node.data != .string) return error.InvalidDhtArgument;
    return tree.bytes(node.data.string) orelse return error.InvalidDhtArgument;
}

const DhtScenario = struct { transport: @import("../net/tcp.zig").Transport, ipv6: bool };

fn dht_publication(scenario: DhtScenario) !void {
    const io = testing_io;
    var fixture: Test = .{};
    try fixture.init();
    defer fixture.deinit();
    fixture.manager.config.?.transport = scenario.transport;
    const listen: Io.net.IpAddress = if (scenario.ipv6)
        .{ .ip6 = .loopback(0) }
    else
        .{ .ip4 = .loopback(0) };
    fixture.manager.config.?.address = listen;
    const address = try fixture.manager.ensure_bound(io);
    const socket = try listen.bind(
        io,
        .{ .mode = .dgram, .protocol = .udp },
    );
    defer socket.close(io);
    const torrent = try fixture.torrent(socket.address);
    const remote: DhtRemote = .{
        .socket = socket,
        .info_hash = torrent.info_hash[0..20].*,
        .node_id = fixture.manager.dht_identity().?,
        .port = address.getPort(),
    };
    var server = try io.concurrent(DhtRemote.serve, .{ remote, io });
    defer _ = server.cancel(io) catch {};
    fixture.manager.config.?.dht_bootstrap = remote.socket.address;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "data", .{ .read = true });
    defer file.close(io);
    defer fixture.manager.stop(io) catch {};
    fixture.live.publish_metadata_v2(torrent);
    try fixture.live.publish_verified(&.{0});
    try fixture.manager.prepare_v2(
        io,
        torrent,
        .{ .single = file },
        @splat(3),
        remote.info_hash,
    );
    try fixture.manager.start_epoch(io);
    try server.await(io);
    try await_dht(io, &fixture.monitor, 1);
    try fixture.manager.stop_epoch(io);
    try std.testing.expect(fixture.manager.dht_future != null);
    const identity = fixture.manager.dht_identity().?;
    try fixture.manager.start_epoch(io);
    try std.testing.expectEqualSlices(u8, &identity, &fixture.manager.dht_identity().?);
    var unexpected: [512]u8 = undefined;
    try std.testing.expectError(error.Timeout, socket.receiveTimeout(
        io,
        &unexpected,
        test_timeout(30),
    ));
    fixture.manager.stop_publication(io);
    try std.testing.expect(fixture.manager.dht_future == null);
    const snapshot = fixture.monitor.dht.snapshot();
    try std.testing.expectEqual(@as(u32, 1), snapshot.announces);
    try std.testing.expectEqual(@as(u32, 0), snapshot.failures);
    try std.testing.expectEqual(@as(u32, 1), snapshot.lookups);
}

fn await_dht(io: Io, monitor: *monitor_module.Monitor, count: u32) !void {
    const deadline = Io.Clock.awake.now(io).toMilliseconds() + 2000;
    while (monitor.dht.snapshot().announces < count) {
        if (Io.Clock.awake.now(io).toMilliseconds() >= deadline) return error.Timeout;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
}

test "direct v2 discovery: DHT announces actual TCP and UDP ports in both IP families" {
    for ([_]DhtScenario{
        .{ .transport = .tcp, .ipv6 = false }, .{ .transport = .utp, .ipv6 = false },
        .{ .transport = .tcp, .ipv6 = true },  .{ .transport = .utp, .ipv6 = true },
    }) |scenario| try dht_publication(scenario);
}

const CancellationWatch = struct {
    controller: *@import("file_policy.zig").Controller,
    finished: std.atomic.Value(bool) = .init(false),

    fn run(self: *CancellationWatch, io: Io) !void {
        const deadline = Io.Clock.awake.now(io).toMilliseconds() + 1000;
        while (!self.finished.load(.acquire)) {
            if (Io.Clock.awake.now(io).toMilliseconds() >= deadline) {
                std.debug.print("direct transfer cancellation watchdog expired\n", .{});
                self.controller.report_external_failure(io, error.TestCancellationTimeout);
                return;
            }
            try io.sleep(.fromMilliseconds(1), .awake);
        }
    }
};

fn cancel_transfer(
    io: Io,
    transfer: *Io.Future(@typeInfo(@TypeOf(run)).@"fn".return_type.?),
    controller: *@import("file_policy.zig").Controller,
) !void {
    var watch: CancellationWatch = .{ .controller = controller };
    var watchdog = try io.concurrent(CancellationWatch.run, .{ &watch, io });
    defer _ = watchdog.cancel(io) catch {};
    const result = transfer.cancel(io);
    watch.finished.store(true, .release);
    return result;
}
