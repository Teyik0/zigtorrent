const std = @import("std");
const zigtorrent = @import("zigtorrent");
const peer_report = @import("peer_report.zig");
const magnet_cli = @import("magnet.zig");
const Io = std.Io;

pub fn run_server(
    allocator: std.mem.Allocator,
    io: Io,
    args: []const []const u8,
    writer: *Io.Writer,
) !void {
    const persistent = std.mem.eql(u8, args[1], "dht-serve-cache");
    const optional_index: usize = if (persistent) 4 else 3;
    if (args.len < optional_index or args.len > optional_index + 2)
        return error.InvalidArguments;
    const timeout_ms = if (args.len > optional_index)
        std.fmt.parseInt(u32, args[optional_index], 10) catch return error.InvalidTimeout
    else
        30000;
    if (timeout_ms == 0) return error.InvalidTimeout;
    const address = try Io.net.IpAddress.parseLiteral(args[2]);
    const bootstrap = if (args.len == optional_index + 2)
        try Io.net.IpAddress.parseLiteral(args[optional_index + 1])
    else
        null;
    const workspace = try allocator.create(zigtorrent.dht_server.Workspace);
    const cache = if (persistent)
        try allocator.create(zigtorrent.dht_routing_store.Store)
    else
        null;
    if (cache) |store| {
        zigtorrent.in_place.assign_defaults(@TypeOf(store.*), store);
        try store.open(io, args[3]);
    }
    defer if (cache) |store| store.close(io);
    const snapshot = try zigtorrent.dht_server.serve(io, .{
        .address = address,
        .timeout_ms = timeout_ms,
        .status = writer,
        .bootstrap = bootstrap,
        .cache = cache,
    }, workspace);
    try writer.print("dht received: {d}, sent: {d}, dropped: {d}\n", .{
        snapshot.received,
        snapshot.sent,
        snapshot.received -| (snapshot.sent +| snapshot.routing_responses),
    });
    try writer.print("dht routing nodes: {d}, queries: {d}, responses: {d}\n", .{
        snapshot.routing_nodes, snapshot.routing_sent, snapshot.routing_responses,
    });
    if (persistent) {
        try writer.writeAll(if (snapshot.cache_replay_pending)
            "dht cache: replay pending, previous snapshot retained\n"
        else
            "dht cache: synchronized\n");
    }
    try writer.flush();
}

pub fn run_peers(
    allocator: std.mem.Allocator,
    io: Io,
    args: []const []const u8,
    writer: *Io.Writer,
) !void {
    if (args.len != 4 and args.len != 5) return error.InvalidArguments;
    if (args[2].len != 40) return error.InvalidInfoHash;
    var hash: [20]u8 = undefined;
    _ = std.fmt.hexToBytes(&hash, args[2]) catch return error.InvalidInfoHash;
    const timeout_ms = if (args.len == 5) try std.fmt.parseInt(u32, args[4], 10) else 30000;
    if (timeout_ms == 0 or timeout_ms > 60000) return error.InvalidTimeout;
    const workspace = try allocator.create(zigtorrent.dht_lookup.Workspace);
    var identity: [20]u8 = undefined;
    io.random(&identity);
    const peers = try zigtorrent.dht_lookup.get_peers(io, .{
        .bootstrap = try Io.net.IpAddress.parseLiteral(args[3]),
        .info_hash = hash,
        .node_id = identity,
        .deadline_ms = Io.Clock.awake.now(io).toMilliseconds() + timeout_ms,
        .timeout_ms = @min(timeout_ms, 3000),
    }, workspace);
    try writer.print("peers: {d}\n", .{peers.len});
    for (peers) |peer| try writer.print("peer: {f}\n", .{peer});
    try writer.flush();
}

pub fn run_magnet(
    allocator: std.mem.Allocator,
    io: Io,
    args: []const []const u8,
    writer: *Io.Writer,
    transport: zigtorrent.tcp.Transport,
) !void {
    if (args.len != 5 and args.len != 6) return error.InvalidArguments;
    const bootstrap = try Io.net.IpAddress.parseLiteral(args[3]);
    var normalized: [5][]const u8 = .{
        args[0],
        if (std.mem.eql(u8, args[1], "magnet-dht-resume")) "magnet-resume" else "magnet",
        args[2],
        args[4],
        if (args.len == 6) args[5] else "30000",
    };
    return magnet_cli.run_with_dht(allocator, io, &normalized, writer, bootstrap, transport);
}

pub fn run_seed(
    allocator: std.mem.Allocator,
    io: Io,
    args: []const []const u8,
    writer: *Io.Writer,
) !void {
    if (args.len < 6 or args.len > 8) return error.InvalidArguments;
    const input = try Io.Dir.cwd().openFile(io, args[2], .{});
    defer input.close(io);
    var read_buffer: [4096]u8 = undefined;
    var reader = input.reader(io, &read_buffer);
    const source = try reader.interface.allocRemaining(allocator, .limited(1024 * 1024));
    const workspace = try allocator.create(zigtorrent.seed.Workspace);
    const files = try allocator.alloc(zigtorrent.torrent.File, 4096);
    const paths = try allocator.alloc(zigtorrent.bencode.Span, 16384);
    const torrent = try zigtorrent.torrent.parse(source, .{
        .nodes = workspace.begin_startup(),
        .files = files,
        .path_components = paths,
    });
    var monitor: zigtorrent.seed_monitor.Monitor = .{};
    const result = zigtorrent.seed.serve_with_workspace(io, torrent, .{
        .address = try Io.net.IpAddress.parseLiteral(args[3]),
        .source_path = args[4],
        .dht_bootstrap = try Io.net.IpAddress.parseLiteral(args[5]),
        .status = writer,
        .monitor = &monitor,
        .peer_failed = peer_report.peer_failed,
        .timeout_ms = if (args.len >= 7) try std.fmt.parseInt(u32, args[6], 10) else 30000,
        .connections_limit = if (args.len == 8) try std.fmt.parseInt(u16, args[7], 10) else 1,
    }, workspace);
    const dht = monitor.dht.snapshot();
    try writer.print("dht: {s}, lookups: {d}, announces: {d}, failures: {d}, error: {s}\n", .{
        @tagName(dht.phase), dht.lookups, dht.announces, dht.failures, dht.error_name,
    });
    try writer.flush();
    try result;
}
