const std = @import("std");
const Io = std.Io;
const zigtorrent = @import("zigtorrent");

const engine_settle_ms_max = 2000;

const Uri = struct {
    parameters: [zigtorrent.magnet.parameters_max]zigtorrent.magnet.Parameter,
    decoded: [zigtorrent.magnet.source_bytes_max]u8,
};

pub fn run(
    allocator: std.mem.Allocator,
    io: Io,
    args: []const []const u8,
    writer: *Io.Writer,
    transport: zigtorrent.tcp.Transport,
) !void {
    if (args.len < 4 or args.len > 6) return error.InvalidArguments;
    const timeout_ms = if (args.len >= 5) try std.fmt.parseInt(u32, args[4], 10) else 30000;
    if (timeout_ms == 0 or timeout_ms > 60000) return error.InvalidTimeout;
    const uri = try allocator.create(Uri);
    const magnet = try zigtorrent.magnet.parse(args[2], .{
        .parameters = &uri.parameters,
        .decoded = &uri.decoded,
    });
    if (magnet.info_hash_v2 == null) return error.UnsupportedFormat;
    const engine = try allocator.create(zigtorrent.engine.Engine);
    engine.prepare();
    try engine.init_with_options(.{ .network_autostart = false });
    defer engine.deinit();
    engine.network.encryption = .{};
    const handle = try engine.start(.{
        .transport = transport,
        .magnet = args[2],
        .output_path = args[3],
        .timeout_ms = timeout_ms,
        .resume_existing = std.mem.eql(u8, args[1], "magnet-v2-resume"),
        .dht_bootstrap = if (args.len == 6) try Io.net.IpAddress.parseLiteral(args[5]) else null,
    });
    const deadline_ms = Io.Clock.awake.now(io).toMilliseconds() + timeout_ms;
    const settle_deadline_ms = deadline_ms + engine_settle_ms_max;
    while (Io.Clock.awake.now(io).toMilliseconds() <= settle_deadline_ms) {
        const snapshot = try engine.snapshot(handle);
        if (snapshot.state == .complete or snapshot.state == .failed) {
            try engine.completion(handle);
            const torrent = try engine.metadata_v2(handle);
            try writer.print("v2 magnet download complete\ninfo hash: {x}\n", .{torrent.info_hash});
            try writer.flush();
            return;
        }
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    return error.Timeout;
}
