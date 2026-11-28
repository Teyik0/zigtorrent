const std = @import("std");
const zigtorrent = @import("zigtorrent");
const Io = std.Io;

pub fn run(
    allocator: std.mem.Allocator,
    io: Io,
    args: []const []const u8,
    writer: *Io.Writer,
    transport: zigtorrent.tcp.Transport,
) !void {
    if (args.len != 5 and args.len != 6) return error.InvalidArguments;
    if (std.mem.eql(u8, args[1], "metadata-v2"))
        return run_v2(allocator, io, args, writer, transport);
    if (args[2].len != 40) return error.InvalidInfoHash;
    var hash: [20]u8 = undefined;
    _ = std.fmt.hexToBytes(&hash, args[2]) catch return error.InvalidInfoHash;
    const workspace = try allocator.create(zigtorrent.metadata_download.Workspace);
    const network = if (transport == .utp)
        try allocator.create(zigtorrent.utp_stream.Workspace)
    else
        null;
    const bytes = try zigtorrent.metadata_download.fetch(io, .{
        .transport = transport,
        .utp_workspace = network,
        .address = try Io.net.IpAddress.parseLiteral(args[3]),
        .info_hash = hash,
        .timeout_ms = if (args.len == 6) try std.fmt.parseInt(u32, args[5], 10) else 30000,
    }, workspace);
    const file = try Io.Dir.cwd().createFile(io, args[4], .{ .exclusive = true });
    defer file.close(io);
    try file.writePositionalAll(io, bytes, 0);
    try file.sync(io);
    try writer.print("verified metadata: {d} bytes\ninfo hash: {x}\n", .{ bytes.len, hash });
    try writer.flush();
}

const V2Buffers = struct {
    files: [64]zigtorrent.torrent_v2.File,
    paths: [4096]zigtorrent.bencode.Span,
};

fn run_v2(
    allocator: std.mem.Allocator,
    io: Io,
    args: []const []const u8,
    writer: *Io.Writer,
    transport: zigtorrent.tcp.Transport,
) !void {
    if (args[2].len != 64) return error.InvalidInfoHash;
    var hash: [32]u8 = undefined;
    _ = std.fmt.hexToBytes(&hash, args[2]) catch return error.InvalidInfoHash;
    const timeout_ms = if (args.len == 6) try std.fmt.parseInt(u32, args[5], 10) else 30000;
    if (timeout_ms == 0 or timeout_ms > 60000) return error.InvalidTimeout;
    const workspace = try allocator.create(zigtorrent.metadata_download.Workspace);
    const buffers = try allocator.create(V2Buffers);
    const network = if (transport == .utp)
        try allocator.create(zigtorrent.utp_stream.Workspace)
    else
        null;
    const bytes = try zigtorrent.metadata_download.fetch_v2(io, .{
        .transport = transport,
        .utp_workspace = network,
        .address = try Io.net.IpAddress.parseLiteral(args[3]),
        .info_hash = hash,
        .timeout_ms = timeout_ms,
    }, workspace);
    const torrent = try zigtorrent.torrent_v2.parse_info(bytes, .{
        .nodes = &workspace.nodes,
        .files = &buffers.files,
        .path_components = &buffers.paths,
    });
    const file = try Io.Dir.cwd().createFile(io, args[4], .{ .exclusive = true });
    defer file.close(io);
    try file.writePositionalAll(io, bytes, 0);
    try file.sync(io);
    try writer.print("verified v2 metadata: {d} bytes\ninfo hash: {x}\nfiles: {d}\n", .{
        bytes.len, torrent.info_hash, torrent.files.len,
    });
    try writer.flush();
}
