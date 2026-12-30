const std = @import("std");
const zigtorrent = @import("zigtorrent");
const Io = std.Io;

pub const std_options: std.Options = .{ .signal_stack_size = null };

const Engine = zigtorrent.engine.Engine;
const Mode = enum { pause, remove, close, webseed };

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 6) return error.MissingArgument;
    const allocator = std.heap.page_allocator;
    const mode = std.meta.stringToEnum(Mode, args[1]) orelse return error.InvalidMode;
    const percent = try std.fmt.parseInt(u64, args[2], 10);
    const peers = try std.fmt.parseInt(u8, args[5], 10);
    const cwd = Io.Dir.cwd();
    const source = try cwd.readFileAlloc(init.io, args[3], allocator, .limited(1 << 22));
    var uri_bytes: [128]u8 = undefined;
    const uri = try magnet(source, &uri_bytes);
    const engine = &(try zigtorrent.lazy_memory.alloc(allocator, Engine, 1))[0];
    zigtorrent.lazy_memory.assign_defaults(allocator, Engine, engine);
    try engine.init_with_options(.{
        .network_autostart = false,
        .download_peers_max = 64,
        .active_transfers_max = 4,
        .transfers_capacity = 32,
        .transfers_limit = 32,
    });
    var settings: zigtorrent.engine.network_settings.Settings = .{};
    settings.allow_multiple_connections_per_ip = true;
    settings.encryption.out_policy = .disabled;
    settings.allow_local_web_seeds = true;
    try engine.apply_settings(settings);
    const io = engine.runtime.io();
    const handle = try engine.start(.{
        .magnet = uri,
        .torrent = source,
        .output_path = args[4],
        .timeout_ms = 4294967295,
        .keep_discovering = true,
        .swarm = .{ .peers_max = 64 },
    });
    for (0..peers) |index| {
        const address: Io.net.IpAddress = .{ .ip4 = .{
            .bytes = .{ 127, 0, 0, @intCast(index + 2) },
            .port = @intCast(21000 + index),
        } };
        for (0..5000) |_| {
            engine.lock_calls();
            const joined = engine.connect_peer(handle, address);
            engine.unlock_calls();
            _ = joined catch |err| {
                if (err == error.TransferNotRunning) break;
                try io.sleep(.fromMilliseconds(1), .awake);
                continue;
            };
            break;
        } else return error.PeerNotAdded;
    }
    var reached: u64 = 0;
    while (true) {
        engine.lock_calls();
        const observed = engine.snapshot(handle);
        engine.unlock_calls();
        const now = try observed;
        const total = @max(now.progress.total_bytes, 1);
        reached = now.progress.verified_bytes * 100 / total;
        if (now.state != .running) return say(init.io, "early", @tagName(now.state), 0, reached);
        if (now.progress.total_bytes != 0 and reached >= percent) break;
        try io.sleep(.fromMicroseconds(200), .awake);
    }
    const started = Io.Clock.awake.now(init.io);
    engine.lock_calls();
    switch (mode) {
        .pause => _ = try engine.pause(handle),
        .remove => try engine.remove(handle),
        .close => {},
        .webseed => _ = try engine.add_web_seed(handle, .{ .url = "http://127.0.0.1:9/data" }),
    }
    engine.unlock_calls();
    if (mode == .close) try engine.close();
    const elapsed_ns = started.untilNow(init.io, .awake).nanoseconds;
    try say(init.io, "answered", "stopped", @intCast(@divTrunc(elapsed_ns, 1000)), reached);
    if (mode == .remove or mode == .close) std.process.exit(0);
    if (mode == .pause) {
        engine.lock_calls();
        defer engine.unlock_calls();
        _ = try engine.resume_transfer(handle);
    }
    while (true) {
        engine.lock_calls();
        const observed = engine.snapshot(handle);
        engine.unlock_calls();
        const now = try observed;
        if (now.state == .complete) break;
        if (now.state == .failed) return say(init.io, "resumed", now.error_name, 0, 0);
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    try say(init.io, "resumed", "complete", 0, 100);
    std.process.exit(0);
}

fn say(io: Io, what: []const u8, state: []const u8, elapsed_us: u64, percent: u64) !void {
    var output: [160]u8 = undefined;
    const line = try std.fmt.bufPrint(&output, "{s} {s} {d} {d}\n", .{
        what, state, elapsed_us, percent,
    });
    try Io.File.stdout().writeStreamingAll(io, line);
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
