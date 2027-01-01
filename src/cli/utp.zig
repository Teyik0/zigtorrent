const std = @import("std");
const zigtorrent = @import("zigtorrent");
const peer_report = @import("peer_report.zig");
const Io = std.Io;

pub fn run(
    allocator: std.mem.Allocator,
    io: Io,
    args: []const []const u8,
    writer: *Io.Writer,
) !void {
    if (args.len < 5) return error.InvalidArguments;
    const seeding = std.mem.eql(u8, args[1], "seed-utp");
    if (args.len > (if (seeding) @as(usize, 7) else 6))
        return error.InvalidArguments;
    const timeout_ms = if (args.len >= 6) try std.fmt.parseInt(u32, args[5], 10) else 30000;
    if (timeout_ms == 0 or timeout_ms > 60000) return error.InvalidTimeout;
    const address = try Io.net.IpAddress.parseLiteral(args[3]);
    const connections_limit: u16 = if (args.len == 7)
        std.fmt.parseInt(u16, args[6], 10) catch return error.InvalidConnectionLimit
    else
        1;
    if (connections_limit > 128) return error.InvalidConnectionLimit;
    if (seeding) {
        try zigtorrent.utp_address.validate_listen(address);
    } else try zigtorrent.utp_address.validate_peer(address);
    const file = try Io.Dir.cwd().openFile(io, args[2], .{ .allow_directory = false });
    defer file.close(io);
    var buffer: [4096]u8 = undefined;
    var reader = file.reader(io, &buffer);
    const source = try reader.interface.allocRemaining(allocator, .limited(1 << 20));
    const capacity = @min(source.len / 2 + 2, 65536);
    const nodes = try allocator.alloc(zigtorrent.bencode.Node, capacity);
    const torrent = try zigtorrent.torrent.parse(source, .{
        .nodes = nodes,
        .files = try allocator.alloc(zigtorrent.torrent.File, capacity),
        .path_components = try allocator.alloc(zigtorrent.bencode.Span, capacity),
    });
    if (seeding) {
        const workspace = try allocator.create(zigtorrent.utp_seed.Workspace);
        return zigtorrent.utp_seed.serve(io, torrent, .{
            .address = address,
            .source_path = args[4],
            .timeout_ms = timeout_ms,
            .status = writer,
            .connections_limit = connections_limit,
            .peer_failed = peer_report.peer_failed,
        }, .{ .workspace = workspace, .metadata_nodes = nodes });
    }
    const workspace = try allocator.create(zigtorrent.utp_download.Workspace);
    try zigtorrent.utp_download.fetch(io, torrent, .{
        .address = address,
        .output_path = args[4],
        .timeout_ms = timeout_ms,
        .resume_existing = std.mem.eql(u8, args[1], "resume-utp"),
    }, workspace);
    try writer.print("uTP download complete\ninfo hash: {x}\n", .{torrent.info_hash});
    try writer.flush();
}
