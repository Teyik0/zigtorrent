const std = @import("std");
const zigtorrent = @import("zigtorrent");
const peer_report = @import("peer_report.zig");
const Io = std.Io;

const Metadata = struct {
    source: [zigtorrent.torrent_v2.source_bytes_max + 1]u8,
    nodes: [65536]zigtorrent.bencode.Node,
    files: [64]zigtorrent.torrent_v2.File,
    paths: [4096]zigtorrent.bencode.Span,

    fn read(self: *Metadata, io: Io, path: []const u8) !zigtorrent.torrent_v2.Torrent {
        const file = try Io.Dir.cwd().openFile(io, path, .{ .allow_directory = false });
        defer file.close(io);
        if ((try file.stat(io)).kind != .file) return error.InvalidFileKind;
        const length = try file.readPositionalAll(io, &self.source, 0);
        if (length > zigtorrent.torrent_v2.source_bytes_max) return error.SourceTooLarge;
        return zigtorrent.torrent_v2.parse(self.source[0..length], .{
            .nodes = &self.nodes,
            .files = &self.files,
            .path_components = &self.paths,
        });
    }
};

pub fn run(
    allocator: std.mem.Allocator,
    io: Io,
    args: []const []const u8,
    writer: *Io.Writer,
    transport: zigtorrent.tcp.Transport,
) !void {
    if (args.len != 5 and args.len != 6) return error.InvalidArguments;
    const address = try Io.net.IpAddress.parseLiteral(args[3]);
    if (transport == .utp) try zigtorrent.utp_address.validate_peer(address);
    const timeout_ms = if (args.len == 6) try std.fmt.parseInt(u32, args[5], 10) else 30000;
    if (timeout_ms == 0 or timeout_ms > 60000) return error.InvalidTimeout;
    const metadata = try allocator.create(Metadata);
    const workspace = try allocator.create(zigtorrent.v2_download.Workspace);
    const torrent = try metadata.read(io, args[2]);
    try zigtorrent.v2_download.fetch(io, torrent, .{
        .pex_nodes = &metadata.nodes,
        .transport = transport,
        .address = address,
        .output_path = args[4],
        .timeout_ms = timeout_ms,
        .resume_existing = std.mem.eql(u8, args[1], "resume-v2"),
    }, workspace);
    try writer.print("v2 download complete\ninfo hash: {x}\n", .{torrent.info_hash});
    try writer.flush();
}

pub fn run_seed(
    allocator: std.mem.Allocator,
    io: Io,
    args: []const []const u8,
    writer: *Io.Writer,
    transport: zigtorrent.tcp.Transport,
) !void {
    if (args.len < 5 or args.len > 7) return error.InvalidArguments;
    const timeout_ms = if (args.len >= 6) try std.fmt.parseInt(u32, args[5], 10) else 30000;
    if (timeout_ms == 0 or timeout_ms > 60000) return error.InvalidTimeout;
    const connections_limit = if (args.len == 7)
        std.fmt.parseInt(u16, args[6], 10) catch return error.InvalidConnectionLimit
    else
        1;
    if (connections_limit == 0 or connections_limit > 128) return error.InvalidConnectionLimit;
    const address = try Io.net.IpAddress.parseLiteral(args[3]);
    if (transport == .utp) try zigtorrent.utp_address.validate_listen(address);
    const metadata = try allocator.create(Metadata);
    const workspace = try allocator.create(zigtorrent.v2_seed.Workspace);
    const torrent = try metadata.read(io, args[2]);
    try zigtorrent.v2_seed.serve_with_workspace(io, torrent, .{
        .transport = transport,
        .address = address,
        .source_path = args[4],
        .status = writer,
        .timeout_ms = timeout_ms,
        .connections_limit = connections_limit,
        .peer_failed = peer_report.peer_failed,
        .announce_trackers = std.mem.eql(u8, args[1], "seed-v2-trackers"),
    }, workspace);
}
