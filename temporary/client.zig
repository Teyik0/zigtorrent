const std = @import("std");
const zigtorrent = @import("zigtorrent");
const Io = std.Io;

pub const std_options: std.Options = .{ .signal_stack_size = null };

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 5) return error.MissingArgument;
    const allocator = std.heap.page_allocator;
    const peers_max: u8 = LIMIT;
    const limit: Io.Limit = .limited(1 << 22);
    const source = try Io.Dir.cwd().readFileAlloc(init.io, args[2], allocator, limit);
    var uri_bytes: [128]u8 = undefined;
    const uri = try magnet(source, &uri_bytes);
    const Engine = zigtorrent.engine.Engine;
    const engine = &(try zigtorrent.lazy_memory.alloc(allocator, Engine, 1))[0];
    zigtorrent.lazy_memory.assign_defaults(allocator, Engine, engine);
    try engine.init_with_options(.{
        .network_autostart = false,
        .download_peers_max = 40,
        .active_transfers_max = 4,
        .transfers_capacity = 32,
        .transfers_limit = 32,
    });
    var settings: zigtorrent.engine.network_settings.Settings = .{};
    settings.allow_multiple_connections_per_ip = true;
    settings.encryption.out_policy = .disabled;
    try engine.apply_settings(settings);
    const io = engine.runtime.io();
    const started = Io.Clock.awake.now(io);
    const handle = try engine.start(.{
        .magnet = uri,
        .torrent = source,
        .output_path = args[3],
        .timeout_ms = 170000,
        .keep_discovering = true,
        .transport = if (std.mem.eql(u8, args[1], "utp")) .utp else .tcp,
        .swarm = .{ .peers_max = peers_max },
    });
    for (args[4..], 0..) |text, added| {
        if (added == 100) try io.sleep(.fromMilliseconds(60), .awake);
        const port = try std.fmt.parseInt(u16, text, 10);
        for (0..2000) |_| {
            _ = engine.connect_peer(handle, .{ .ip4 = .loopback(port) }) catch |err| {
                if (err == error.TransferNotRunning) break;
                try io.sleep(.fromMilliseconds(1), .awake);
                continue;
            };
            break;
        } else return error.PeerNotAdded;
    }
    try wait_complete(engine, handle, started);
    const elapsed_ns = started.untilNow(io, .awake).nanoseconds;
    var output: [64]u8 = undefined;
    const seconds = @as(f64, @floatFromInt(elapsed_ns)) / std.time.ns_per_s;
    const line = try std.fmt.bufPrint(&output, "{{\"seconds\":{d}}}\n", .{seconds});
    try Io.File.stdout().writeStreamingAll(init.io, line);
    std.process.exit(0);
}

fn magnet(source: []const u8, output: []u8) ![]const u8 {
    const key = std.mem.find(u8, source, "4:info") orelse return error.MissingInfo;
    const info_start = key + "4:info".len;
    if (std.mem.findLast(u8, source, "12:piece layers")) |layers| {
        var hash: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(source[info_start..layers], &hash, .{});
        const text = std.fmt.bytesToHex(&hash, .lower);
        return std.fmt.bufPrint(output, "magnet:?xt=urn:btmh:1220{s}", .{text});
    }
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(source[info_start .. source.len - 1], &hash, .{});
    const text = std.fmt.bytesToHex(&hash, .lower);
    return std.fmt.bufPrint(output, "magnet:?xt=urn:btih:{s}", .{text});
}

fn wait_complete(engine: anytype, handle: anytype, started: Io.Timestamp) !void {
    const io = engine.runtime.io();
    while (true) {
        const snapshot = try engine.snapshot(handle);
        if (snapshot.state == .complete) return;
        if (snapshot.state == .failed) {
            std.debug.print("failed: {s}\n", .{snapshot.error_name});
            return error.DownloadFailed;
        }
        const slow = started.untilNow(io, .awake).nanoseconds > 400 * std.time.ns_per_ms;
        try io.sleep(.fromMicroseconds(if (slow) 5000 else 500), .awake);
    }
}
