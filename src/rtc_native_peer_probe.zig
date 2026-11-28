const std = @import("std");
const rtc_peer = @import("session/rtc_peer.zig");
const seed = @import("session/browser_seed.zig");
const download = @import("session/browser_download.zig");
const runtime_module = @import("io/runtime.zig");
const Io = std.Io;

pub const content_bytes_max = 8 * 1024 * 1024;
pub const finish_ms = 45000;
const Mode = enum { seed, download };

const Resources = struct {
    discovery: *rtc_peer.Discovery,
    workspace: *rtc_peer.Workspace,
    seed: *seed.Workspace,
    download: *download.Workspace,
    torrent: []u8,
    content: []u8,
};

const Arguments = struct {
    mode: Mode,
    tracker_url: []const u8,
    tracker_address: Io.net.IpAddress,
    bind: Io.net.IpAddress,
    torrent_path: []const u8,
    data_path: []const u8,
    peer_id: [20]u8,
};

pub fn main(init: std.process.Init) u8 {
    execute(init) catch |err| {
        var buffer: [256]u8 = undefined;
        var writer = Io.File.stderr().writer(init.io, &buffer);
        writer.interface.print("error: {s}\n", .{@errorName(err)}) catch return 1;
        writer.interface.flush() catch return 1;
        return 1;
    };
    return 0;
}

fn execute(init: std.process.Init) !void {
    const arguments = try parse_arguments(init);
    const allocator = init.arena.allocator();
    const resources: Resources = .{
        .discovery = try allocator.create(rtc_peer.Discovery),
        .workspace = try allocator.create(rtc_peer.Workspace),
        .seed = try allocator.create(seed.Workspace),
        .download = try allocator.create(download.Workspace),
        .torrent = try allocator.alloc(u8, seed.source_bytes_max),
        .content = try allocator.alloc(u8, content_bytes_max),
    };
    var runtime: runtime_module.Runtime = undefined;
    try runtime.init();
    defer runtime.deinit();
    const io = runtime.io();
    const finish: Io.Timeout = .{ .deadline = .{
        .clock = .awake,
        .raw = Io.Clock.awake.now(io).addDuration(.fromMilliseconds(finish_ms)),
    } };
    const torrent = try load(io, arguments.torrent_path, resources.torrent);
    switch (arguments.mode) {
        .seed => try run_seed(io, arguments, resources, torrent, finish),
        .download => try run_download(io, arguments, resources, torrent, finish),
    }
}

fn parse_arguments(init: std.process.Init) !Arguments {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 8) return error.InvalidArguments;
    var peer_id: [20]u8 = undefined;
    if ((try std.fmt.hexToBytes(&peer_id, args[7])).len != 20) return error.InvalidPeerId;
    return .{
        .mode = std.meta.stringToEnum(Mode, args[1]) orelse return error.InvalidMode,
        .tracker_url = args[2],
        .tracker_address = try Io.net.IpAddress.parseLiteral(args[3]),
        .bind = try Io.net.IpAddress.parseLiteral(args[4]),
        .torrent_path = args[5],
        .data_path = args[6],
        .peer_id = peer_id,
    };
}

fn discovery_options(
    arguments: Arguments,
    endpoints: []const rtc_peer.Endpoint,
    info_hash: [20]u8,
    finish: Io.Timeout,
) rtc_peer.Options {
    return .{
        .trackers = endpoints,
        .info_hash = info_hash,
        .peer_id = arguments.peer_id,
        .role = if (arguments.mode == .seed) .seed else .download,
        .bind = arguments.bind,
        .finish = finish,
    };
}

fn endpoint(arguments: Arguments) rtc_peer.Endpoint {
    return .{
        .url = arguments.tracker_url,
        .address = arguments.tracker_address,
        .provenance = .configured,
        .routing = .direct_public,
        .scope = .public_v1,
    };
}

fn run_seed(
    io: Io,
    arguments: Arguments,
    resources: Resources,
    torrent: []const u8,
    finish: Io.Timeout,
) !void {
    const content = try load(io, arguments.data_path, resources.content);
    var session: seed.Session = .{};
    defer session.cancel();
    try session.init(resources.seed, torrent, .{
        .peer_id = arguments.peer_id,
        .now_ms = now_ms(io),
        .deadline_ms = @intCast(finish.deadline.raw.toMilliseconds()),
    });
    if (session.total_bytes != content.len) return error.SourceLengthMismatch;
    while (session.action() == .read) try rtc_peer.supply_seed(&session, content, now_ms(io));
    if (session.action() != .ready) return session.failure orelse error.SourceNotVerified;
    const endpoints = [1]rtc_peer.Endpoint{endpoint(arguments)};
    const discovery = resources.discovery;
    try discovery.start(io, resources.workspace, discovery_options(
        arguments,
        &endpoints,
        session.torrent.info_hash,
        finish,
    ));
    defer discovery.cancel();
    try report(io, "ready", session.torrent.info_hash, session.verified_bytes, 0);
    const stream = try discovery.connect();
    try rtc_peer.serve_seed(&session, stream, content, discovery.remote_peer_id);
    const drained = try discovery.drain(0);
    try discovery.finish(.{ .left_bytes = 0, .uploaded_bytes = session.uploaded_bytes });
    try report(io, @tagName(drained), session.torrent.info_hash, 0, session.uploaded_bytes);
}

fn run_download(
    io: Io,
    arguments: Arguments,
    resources: Resources,
    torrent: []const u8,
    finish: Io.Timeout,
) !void {
    var session: download.Session = .{};
    defer session.cancel();
    try session.init(resources.download, torrent, .{
        .peer_id = arguments.peer_id,
        .now_ms = now_ms(io),
        .timeout_ms = finish_ms,
    });
    if (session.total_bytes > resources.content.len) return error.ContentTooLarge;
    const output = resources.content[0..@intCast(session.total_bytes)];
    const endpoints = [1]rtc_peer.Endpoint{endpoint(arguments)};
    var options = discovery_options(arguments, &endpoints, session.info_hash, finish);
    options.left_bytes = session.total_bytes;
    const discovery = resources.discovery;
    try discovery.start(io, resources.workspace, options);
    defer discovery.cancel();
    try report(io, "ready", session.info_hash, 0, 0);
    const stream = try discovery.connect();
    try rtc_peer.download(&session, stream, output, discovery.remote_peer_id);
    const drained = try discovery.drain(rtc_peer.linger_ms_default);
    try discovery.finish(.{
        .left_bytes = 0,
        .downloaded_bytes = session.total_bytes,
        .uploaded_bytes = 0,
    });
    try store(io, arguments.data_path, output);
    try report(io, @tagName(drained), session.info_hash, session.verified_bytes, 0);
}

fn report(io: Io, event: []const u8, info_hash: [20]u8, verified: u64, uploaded: u64) !void {
    var buffer: [512]u8 = undefined;
    var writer = Io.File.stdout().writer(io, &buffer);
    try writer.interface.print(
        "{{\"event\":\"{s}\",\"info_hash\":\"{x}\",\"verified\":{d},\"uploaded\":{d}}}\n",
        .{ event, &info_hash, verified, uploaded },
    );
    try writer.interface.flush();
}

fn now_ms(io: Io) u64 {
    return @intCast(@max(0, Io.Clock.awake.now(io).toMilliseconds()));
}

fn store(io: Io, path: []const u8, bytes: []const u8) !void {
    const file = try Io.Dir.cwd().createFile(io, path, .{});
    defer file.close(io);
    var buffer: [4096]u8 = undefined;
    var writer = file.writer(io, &buffer);
    try writer.interface.writeAll(bytes);
    try writer.interface.flush();
}

fn load(io: Io, path: []const u8, output: []u8) ![]u8 {
    const file = try Io.Dir.cwd().openFile(io, path, .{});
    defer file.close(io);
    var buffer: [1024]u8 = undefined;
    var reader = file.reader(io, &buffer);
    const length = try reader.interface.readSliceShort(output);
    _ = reader.interface.takeByte() catch |err| {
        if (err == error.EndOfStream) return output[0..length];
        return err;
    };
    return error.InputTooLarge;
}
