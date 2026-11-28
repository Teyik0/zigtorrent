const std = @import("std");
const zt = @import("zigtorrent");
const Measure = @import("measure.zig").Measure;
const Io = std.Io;

const Options = struct {
    torrent_path: []const u8,
    peer: []const u8,
    output_path: []const u8,
    resume_existing: bool,
    timeout_ms: u32,

    fn parse(args: []const []const u8) !Options {
        if (args.len != 6) return error.InvalidArguments;
        const resume_existing = std.mem.eql(u8, args[1], "resume");
        if (!resume_existing and !std.mem.eql(u8, args[1], "fetch"))
            return error.InvalidArguments;
        const timeout_ms = try std.fmt.parseInt(u32, args[5], 10);
        if (timeout_ms == 0 or timeout_ms > 120000) return error.InvalidTimeout;
        return .{
            .torrent_path = args[2],
            .peer = args[3],
            .output_path = args[4],
            .resume_existing = resume_existing,
            .timeout_ms = timeout_ms,
        };
    }
};

pub fn main(init: std.process.Init) !void {
    var measure = try Measure.init();
    try measure.record("startup", 0);
    const allocator = init.arena.allocator();
    const options = try Options.parse(try init.minimal.args.toSlice(allocator));
    const torrent = try read_torrent(allocator, init.io, options.torrent_path);
    var uri_bytes: [256]u8 = undefined;
    const uri = try make_uri(&uri_bytes, torrent.info_hash, options.peer);
    const engine = try allocator.create(zt.engine.Engine);
    engine.* = .{};
    try engine.init_with_options(.{ .network_autostart = false });
    defer engine.deinit();
    try measure.record("verifying", 0);
    const handle = try engine.start(.{
        .magnet = uri,
        .torrent = torrent.source,
        .output_path = options.output_path,
        .resume_existing = options.resume_existing,
        .timeout_ms = options.timeout_ms,
        .peer_timeout_ms = @min(options.timeout_ms, 60000),
    });
    errdefer engine.remove(handle) catch {};
    try observe(engine, handle, &measure, .{
        .timeout_ms = options.timeout_ms,
        .length_bytes = torrent.length_bytes,
    });
    try engine.remove(handle);
    try measure.record("shutdown", torrent.length_bytes);
    try engine.close();
    try measure.record("completed", torrent.length_bytes);
    var output: [8192]u8 = undefined;
    var writer = Io.File.stdout().writer(init.io, &output);
    try measure.write(&writer.interface);
}

const Observation = struct { timeout_ms: u32, length_bytes: u64 };

fn observe(
    engine: *zt.engine.Engine,
    handle: u32,
    measure: *Measure,
    options: Observation,
) !void {
    const io = engine.runtime.io();
    const finish_ms = try zt.transfer_deadline.finish_ms(.{
        .now_ms = Io.Clock.awake.now(io).toMilliseconds(),
        .timeout_ms = options.timeout_ms,
    });
    while (true) {
        const snapshot = try engine.snapshot(handle);
        if (snapshot.state == .failed) {
            var output: [512]u8 = undefined;
            var writer = Io.File.stderr().writer(io, &output);
            try writer.interface.print("native_engine_failure: {s}\n", .{snapshot.error_name});
            try writer.interface.flush();
            return error.TransferFailed;
        }
        const phase = switch (snapshot.progress.phase) {
            .discovering => "verifying",
            .completed => "flushing",
            else => @tagName(snapshot.progress.phase),
        };
        try measure.record(phase, snapshot.progress.verified_bytes);
        if (snapshot.state == .complete) {
            if (snapshot.progress.total_bytes != options.length_bytes or
                snapshot.progress.verified_bytes != options.length_bytes)
                return error.IncompleteTransfer;
            return;
        }
        if (Io.Clock.awake.now(io).toMilliseconds() >= finish_ms) return error.Timeout;
        try io.sleep(.fromMilliseconds(10), .awake);
    }
}

fn make_uri(output: []u8, info_hash: [20]u8, peer: []const u8) ![]const u8 {
    const address = try Io.net.IpAddress.parseLiteral(peer);
    if (address.getPort() == 0) return error.InvalidPort;
    return std.fmt.bufPrint(output, "magnet:?xt=urn:btih:{s}&x.pe={s}", .{
        std.fmt.bytesToHex(&info_hash, .lower), peer,
    });
}

fn read_torrent(allocator: std.mem.Allocator, io: Io, path: []const u8) !zt.torrent.Torrent {
    const file = try Io.Dir.cwd().openFile(io, path, .{});
    defer file.close(io);
    var buffer: [4096]u8 = undefined;
    var reader = file.reader(io, &buffer);
    const source = try reader.interface.allocRemaining(allocator, .limited(1 << 20));
    return zt.torrent.parse(source, .{
        .nodes = try allocator.alloc(zt.bencode.Node, 65536),
        .files = try allocator.alloc(zt.torrent.File, 64),
        .path_components = try allocator.alloc(zt.bencode.Span, 4096),
    });
}

test "engine phases: arguments preserve mode and reject missing or invalid timeouts" {
    var args = [_][]const u8{ "engine", "fetch", "fixture", "127.0.0.1:1", "output", "120000" };
    const fresh = try Options.parse(&args);
    try std.testing.expect(!fresh.resume_existing);
    try std.testing.expectEqual(@as(u32, 120000), fresh.timeout_ms);
    try std.testing.expectError(error.InvalidArguments, Options.parse(args[0..5]));
    args[1] = "seed";
    try std.testing.expectError(error.InvalidArguments, Options.parse(&args));
    args[1] = "resume";
    try std.testing.expect((try Options.parse(&args)).resume_existing);
    args[5] = "0";
    try std.testing.expectError(error.InvalidTimeout, Options.parse(&args));
    args[5] = "4294967296";
    try std.testing.expectError(error.Overflow, Options.parse(&args));
    args[5] = "120001";
    try std.testing.expectError(error.InvalidTimeout, Options.parse(&args));
}

test "engine phases: literal peer and v1 identity form an imported-metadata magnet" {
    var output: [256]u8 = undefined;
    const hash: [20]u8 = @splat(0x12);
    try std.testing.expectEqualStrings(
        "magnet:?xt=urn:btih:1212121212121212121212121212121212121212&x.pe=127.0.0.1:1234",
        try make_uri(&output, hash, "127.0.0.1:1234"),
    );
    try std.testing.expectError(error.InvalidPort, make_uri(&output, hash, "127.0.0.1:0"));
}
