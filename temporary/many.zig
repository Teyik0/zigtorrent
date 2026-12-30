const std = @import("std");
const zigtorrent = @import("zigtorrent");
const Io = std.Io;

pub const std_options: std.Options = .{ .signal_stack_size = null };

const Engine = zigtorrent.engine.Engine;
const torrents_max = 4;

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const torrents = try std.fmt.parseInt(u8, args[3], 10);
    const peers = try std.fmt.parseInt(u8, args[4], 10);
    if (torrents > torrents_max) return error.TooManyTorrents;
    const allocator = std.heap.page_allocator;
    const cwd = Io.Dir.cwd();
    const engine = &(try zigtorrent.lazy_memory.alloc(allocator, Engine, 1))[0];
    zigtorrent.lazy_memory.assign_defaults(allocator, Engine, engine);
    try engine.init_with_options(.{
        .network_autostart = false,
        .download_peers_max = 64,
        .active_transfers_max = torrents_max,
        .transfers_capacity = 32,
        .transfers_limit = 32,
    });
    var settings: zigtorrent.engine.network_settings.Settings = .{};
    settings.allow_multiple_connections_per_ip = true;
    settings.encryption.out_policy = .disabled;
    try engine.apply_settings(settings);
    const io = engine.runtime.io();
    const started = Io.Clock.awake.now(io);
    var handles: [torrents_max]u32 = undefined;
    for (0..torrents) |index| {
        const arena = init.arena.allocator();
        const path = try std.fmt.allocPrint(arena, "{s}/t{d}.torrent", .{ args[1], index });
        const source = try cwd.readFileAlloc(init.io, path, allocator, .limited(1 << 22));
        const uri_bytes = try arena.alloc(u8, 128);
        handles[index] = try engine.start(.{
            .magnet = try magnet(source, uri_bytes),
            .torrent = source,
            .output_path = try std.fmt.allocPrint(arena, "{s}/data{d}", .{ args[2], index }),
            .timeout_ms = 600000,
            .keep_discovering = true,
            .swarm = .{ .peers_max = 64 },
        });
    }
    for (0..torrents) |torrent| for (0..peers) |peer| {
        const port = torrent * peers + peer;
        try connect(engine, io, handles[torrent], .{ .ip4 = .{
            .bytes = .{ 127, 0, 0, @intCast(port + 2) },
            .port = @intCast(21000 + port),
        } });
    };
    for (handles[0..torrents]) |handle| while (true) {
        engine.lock_calls();
        const observed = engine.snapshot(handle);
        engine.unlock_calls();
        const snapshot = try observed;
        if (snapshot.state == .complete) break;
        if (snapshot.state == .failed) return error.TransferFailed;
        try io.sleep(.fromMicroseconds(500), .awake);
    };
    const elapsed_ns = started.untilNow(io, .awake).nanoseconds;
    var output: [64]u8 = undefined;
    const seconds = @as(f64, @floatFromInt(elapsed_ns)) / std.time.ns_per_s;
    const line = try std.fmt.bufPrint(&output, "complete {d}\n", .{seconds});
    try Io.File.stdout().writeStreamingAll(init.io, line);
    std.process.exit(0);
}

fn connect(engine: *Engine, io: Io, handle: u32, address: Io.net.IpAddress) !void {
    for (0..2000) |_| {
        engine.lock_calls();
        const joined = engine.connect_peer(handle, address);
        engine.unlock_calls();
        _ = joined catch |err| {
            if (err == error.TransferNotRunning or err == error.PeerBanned) return;
            try io.sleep(.fromMilliseconds(1), .awake);
            continue;
        };
        return;
    }
    return error.PeerNotAdded;
}

fn magnet(source: []const u8, output: []u8) ![]const u8 {
    const key = std.mem.find(u8, source, "4:info") orelse return error.MissingInfo;
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(source[key + "4:info".len .. source.len - 1], &hash, .{});
    const text = std.fmt.bytesToHex(&hash, .lower);
    return std.fmt.bufPrint(output, "magnet:?xt=urn:btih:{s}", .{text});
}
