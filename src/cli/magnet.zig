const std = @import("std");
const zigtorrent = @import("zigtorrent");
const Io = std.Io;
const trust = @import("trust.zig");

const Options = struct {
    transport: zigtorrent.tcp.Transport = .tcp,
    bootstrap: ?Io.net.IpAddress = null,
    tls_root_der: []const u8 = &.{},
};

pub fn run(
    allocator: std.mem.Allocator,
    io: Io,
    args: []const []const u8,
    writer: *Io.Writer,
    transport: zigtorrent.tcp.Transport,
) !void {
    return run_with_dht(allocator, io, args, writer, null, transport);
}

pub fn run_with_dht(
    allocator: std.mem.Allocator,
    io: Io,
    args: []const []const u8,
    writer: *Io.Writer,
    bootstrap: ?Io.net.IpAddress,
    transport: zigtorrent.tcp.Transport,
) !void {
    return run_session(allocator, io, args, writer, .{
        .bootstrap = bootstrap,
        .transport = transport,
    });
}

pub fn run_tls(
    allocator: std.mem.Allocator,
    io: Io,
    args: []const []const u8,
    writer: *Io.Writer,
    transport: zigtorrent.tcp.Transport,
) !void {
    if (args.len < 5 or args.len > 7) return error.InvalidArguments;
    var root: trust.Root = .{};
    const root_der = try root.load(io, args[4]);
    var normalized: [6][]const u8 = undefined;
    normalized[0] = args[0];
    normalized[1] = if (std.mem.eql(u8, args[1], "magnet-tls-resume"))
        "magnet-resume"
    else
        "magnet";
    normalized[2] = args[2];
    normalized[3] = args[3];
    @memcpy(normalized[4..][0 .. args.len - 5], args[5..]);
    return run_session(allocator, io, normalized[0 .. args.len - 1], writer, .{
        .tls_root_der = root_der,
        .transport = transport,
    });
}

fn run_session(
    allocator: std.mem.Allocator,
    io: Io,
    args: []const []const u8,
    writer: *Io.Writer,
    options: Options,
) !void {
    if (args.len < 4 or args.len > 6) return error.InvalidArguments;
    const timeout_ms = if (args.len >= 5) try std.fmt.parseInt(u32, args[4], 10) else 30000;
    if (timeout_ms == 0 or timeout_ms > 60000) return error.InvalidTimeout;
    const parameters = try allocator.alloc(
        zigtorrent.magnet.Parameter,
        zigtorrent.magnet.parameters_max,
    );
    const decoded = try allocator.alloc(u8, zigtorrent.magnet.source_bytes_max);
    const workspace = try allocator.create(zigtorrent.magnet_download.Workspace);
    const magnet = try zigtorrent.magnet.parse(args[2], .{
        .parameters = parameters,
        .decoded = decoded,
    });
    try zigtorrent.magnet_download.get(io, magnet, .{
        .transport = options.transport,
        .output_path = args[3],
        .dht_bootstrap = options.bootstrap,
        .tls_root_der = options.tls_root_der,
        .timeout_ms = timeout_ms,
        .dns_server = if (args.len == 6) try Io.net.IpAddress.parseLiteral(args[5]) else null,
        .resume_existing = std.mem.eql(u8, args[1], "magnet-resume"),
    }, workspace);
    try writer.print("magnet download complete\ninfo hash: {x}\n", .{magnet.info_hash_v1.?});
    try writer.flush();
}
