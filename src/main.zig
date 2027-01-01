const std = @import("std");
const zigtorrent = @import("zigtorrent");
const Io = std.Io;
const magnet_cli = @import("cli/magnet.zig");
const v2_magnet_cli = @import("cli/v2_magnet.zig");
const metadata_cli = @import("cli/metadata.zig");
const tls_cli = @import("cli/tls.zig");
const certificate_cli = @import("cli/certificate.zig");
const dht_cli = @import("cli/dht.zig");
const trust_cli = @import("cli/trust.zig");
const v2_cli = @import("cli/v2.zig");
const utp_cli = @import("cli/utp.zig");
const transport_cli = @import("cli/transport.zig");
const peer_report = @import("cli/peer_report.zig");
const create_cli = @import("cli/create.zig");

pub const std_options: std.Options = .{ .unexpected_error_tracing = false };

const source_bytes_max: usize = 1 << 20;
const nodes_len_max: usize = 64 * 1024;
const read_buffer_len: usize = 4096;

fn print_usage(writer: *Io.Writer) Io.Writer.Error!void {
    try writer.print(
        "usage: zigtorrent <torrent-file>\n" ++
            "zigtorrent create <source-file-or-directory> <new-torrent-file> " ++
            "[piece-length-bytes] [announce-url]\n" ++
            "zigtorrent magnet <magnet-uri> <new-output-file> [timeout-ms] [dns-ip:port]\n" ++
            "zigtorrent magnet-resume <magnet-uri> <existing-output-file> " ++
            "[timeout-ms] [dns-ip:port]\n" ++
            "zigtorrent magnet-tls <magnet-uri> <output> <root.der> " ++
            "[timeout-ms] [dns-ip:port]\n" ++
            "zigtorrent magnet-tls-resume <magnet-uri> <output> <root.der> " ++
            "[timeout-ms] [dns-ip:port]\n" ++
            "zigtorrent seed-tls <torrent-file> <listen-ip:port> <source-path> " ++
            "<root.der> [timeout-ms]\n" ++
            "zigtorrent seed-dht <torrent-file> <listen-ip:port> <source-file> " ++
            "<bootstrap-ip:udp-port> [timeout-ms] [connections-limit]\n" ++
            "zigtorrent dht-peers <40-hex-info-hash> <bootstrap-ip:port> [timeout-ms]\n" ++
            "zigtorrent dht-serve <ip:udp-port> [timeout-ms] [bootstrap-ip:port]\n" ++
            "zigtorrent dht-serve-cache <ip:udp-port> <cache-directory> " ++
            "[timeout-ms] [bootstrap-ip:port]\n" ++
            "zigtorrent magnet-dht <magnet-uri> <bootstrap-ip:port> <output> [timeout-ms]\n" ++
            "zigtorrent magnet-dht-resume <magnet-uri> <bootstrap-ip:port> " ++
            "<output> [timeout-ms]\n" ++
            "zigtorrent magnet-v2 <magnet-uri> <output-dir> [timeout-ms] [dht-bootstrap]\n" ++
            "zigtorrent magnet-v2-resume <magnet-uri> <output-dir> " ++
            "[timeout-ms] [dht-bootstrap]\n" ++
            "zigtorrent metadata-v2 <64-hex-info-hash> <ip:port> " ++
            "<new-info-file> [timeout-ms]\n" ++
            "zigtorrent metadata <40-hex-info-hash> <ip:port> <new-info-file> [timeout-ms]\n" ++
            "zigtorrent fetch-v2 <torrent-file> <ip:port> <output-dir> [timeout-ms]\n" ++
            "zigtorrent resume-v2 <torrent-file> <ip:port> <output-dir> [timeout-ms]\n" ++
            "zigtorrent seed-v2 <torrent-file> <ip:port> <source-dir> " ++
            "[timeout-ms] [connections]\n" ++
            "zigtorrent seed-v2-trackers <torrent-file> <ip:port> <source-dir> " ++
            "[timeout-ms] [connections]\n" ++
            "zigtorrent fetch <torrent-file> <ip:port> <new-output-file> [timeout-ms]\n" ++
            "zigtorrent fetch-utp <torrent-file> <ip:port> <new-output-file> [timeout-ms]\n" ++
            "zigtorrent resume-utp <torrent-file> <ip:port> " ++
            "<existing-output-file> [timeout-ms]\n" ++
            "zigtorrent seed-utp <torrent-file> <ip:port> <source-file> " ++
            "[timeout-ms] [connections-limit]\n" ++
            "zigtorrent resume <torrent-file> <ip:port> <existing-output-file> [timeout-ms]\n" ++
            "zigtorrent get <torrent-file> <tracker-ip:port> <new-output-file> [timeout-ms]\n" ++
            "zigtorrent discover <torrent-file> <tracker-ip:port> <listen-port> [timeout-ms]\n" ++
            "zigtorrent seed <torrent-file> <ip:port> <source-file> " ++
            "[timeout-ms] [connections-limit]\n" ++
            "zigtorrent seed-trackers <torrent-file> <ip:port> <source-file> " ++
            "[timeout-ms] [connections-limit] [min-announce-interval-s]\n" ++
            "zigtorrent tls-get <https-url> <root.der> [timeout-ms]\n" ++
            "zigtorrent tls-get-pem <https-url> <roots.pem> [timeout-ms]\n" ++
            "zigtorrent verify-chain <hostname> <unix-seconds> <root.der> <leaf.der> " ++
            "[intermediate.der ...]\n" ++
            "peer transport suffix: --transport=utp|tcp (default tcp)\n" ++
            "supported: v2 commands, metadata, magnets and magnet DHT/TLS variants\n" ++
            "append after required positionals and optional timeout/DNS/bootstrap/connections\n" ++
            "alias: zt accepts the same commands as zigtorrent\n",
        .{},
    );
    try writer.flush();
}

fn print_torrent_summary(
    torrent: zigtorrent.torrent.Torrent,
    writer: *Io.Writer,
) Io.Writer.Error!void {
    const name = torrent.source[torrent.name.start..torrent.name.end];

    try writer.print("name: {s}\n", .{name});
    try writer.print("total length: {d} bytes\n", .{torrent.length_bytes});
    try writer.print("piece length: {d} bytes\n", .{torrent.piece_length_bytes});
    try writer.print("pieces: {d}\n", .{torrent.piece_count()});
    try writer.print("info hash: {x}\n", .{torrent.info_hash});
    try writer.flush();
}

fn read_source(arena: std.mem.Allocator, io: Io, path: []const u8) ![]u8 {
    const file = try Io.Dir.cwd().openFile(io, path, .{});
    defer file.close(io);
    var read_buffer: [read_buffer_len]u8 = undefined;
    var reader = file.reader(io, &read_buffer);
    return reader.interface.allocRemaining(arena, .limited(source_bytes_max));
}

pub fn main(init: std.process.Init) u8 {
    run(init) catch |err| {
        std.debug.print("error: {s}\n", .{@errorName(err)});
        return 1;
    };
    return 0;
}

fn run(init: std.process.Init) !void {
    const arena: std.mem.Allocator = init.arena.allocator();
    const command = try transport_cli.parse(try init.minimal.args.toSlice(arena));
    const args = command.args;
    var runtime: zigtorrent.io_runtime.Runtime = undefined;
    try runtime.init();
    defer runtime.deinit();
    const io = runtime.io();

    var stdout_buffer: [1024]u8 = undefined;
    var stdout_file_writer: Io.File.Writer = .init(.stdout(), io, &stdout_buffer);
    const stdout_writer = &stdout_file_writer.interface;

    if (args.len < 2) {
        try print_usage(stdout_writer);
        return error.MissingTorrentPath;
    }

    return run_command(arena, io, command, stdout_writer);
}

fn run_command(
    arena: std.mem.Allocator,
    io: Io,
    command: transport_cli.Parsed,
    stdout_writer: *Io.Writer,
) !void {
    const args = command.args;
    if (std.mem.eql(u8, args[1], "create")) {
        return create_cli.run(arena, io, args, stdout_writer);
    }
    if (std.mem.eql(u8, args[1], "magnet-tls") or
        std.mem.eql(u8, args[1], "magnet-tls-resume"))
    {
        return magnet_cli.run_tls(arena, io, args, stdout_writer, command.transport);
    }
    if (std.mem.eql(u8, args[1], "seed-tls")) {
        return run_seed_tls(arena, io, args, stdout_writer);
    }
    if (std.mem.eql(u8, args[1], "tls-get") or std.mem.eql(u8, args[1], "tls-get-pem")) {
        return tls_cli.run(arena, io, args, stdout_writer);
    }
    if (std.mem.eql(u8, args[1], "verify-chain")) {
        return certificate_cli.run(io, args, stdout_writer);
    }
    if (std.mem.eql(u8, args[1], "seed-dht")) {
        return dht_cli.run_seed(arena, io, args, stdout_writer);
    }
    if (std.mem.eql(u8, args[1], "dht-serve") or
        std.mem.eql(u8, args[1], "dht-serve-cache"))
    {
        return dht_cli.run_server(arena, io, args, stdout_writer);
    }
    if (std.mem.eql(u8, args[1], "dht-peers")) {
        return dht_cli.run_peers(arena, io, args, stdout_writer);
    }
    if (std.mem.eql(u8, args[1], "magnet-dht") or
        std.mem.eql(u8, args[1], "magnet-dht-resume"))
    {
        return dht_cli.run_magnet(arena, io, args, stdout_writer, command.transport);
    }

    if (std.mem.eql(u8, args[1], "magnet-v2") or
        std.mem.eql(u8, args[1], "magnet-v2-resume"))
    {
        return v2_magnet_cli.run(arena, io, args, stdout_writer, command.transport);
    }
    if (std.mem.eql(u8, args[1], "fetch-v2") or std.mem.eql(u8, args[1], "resume-v2")) {
        return v2_cli.run(arena, io, args, stdout_writer, command.transport);
    }
    if (std.mem.eql(u8, args[1], "seed-v2") or std.mem.eql(u8, args[1], "seed-v2-trackers")) {
        return v2_cli.run_seed(arena, io, args, stdout_writer, command.transport);
    }

    if (std.mem.eql(u8, args[1], "metadata") or std.mem.eql(u8, args[1], "metadata-v2")) {
        return metadata_cli.run(arena, io, args, stdout_writer, command.transport);
    }

    if (std.mem.eql(u8, args[1], "magnet") or std.mem.eql(u8, args[1], "magnet-resume")) {
        return magnet_cli.run(arena, io, args, stdout_writer, command.transport);
    }

    if (std.mem.eql(u8, args[1], "fetch-utp") or std.mem.eql(u8, args[1], "resume-utp") or
        std.mem.eql(u8, args[1], "seed-utp"))
    {
        return utp_cli.run(arena, io, args, stdout_writer);
    }
    try run_file_command(arena, io, args, stdout_writer, &.{});
}

fn run_seed_tls(
    arena: std.mem.Allocator,
    io: Io,
    args: []const []const u8,
    writer: *Io.Writer,
) !void {
    if (args.len != 6 and args.len != 7) return error.InvalidArguments;
    var root: trust_cli.Root = .{};
    const root_der = try root.load(io, args[5]);
    const normalized: [6][]const u8 = .{
        args[0],
        "seed-trackers",
        args[2],
        args[3],
        args[4],
        if (args.len == 7) args[6] else "30000",
    };
    return run_file_command(arena, io, &normalized, writer, root_der);
}

fn run_file_command(
    arena: std.mem.Allocator,
    io: Io,
    args: []const []const u8,
    stdout_writer: *Io.Writer,
    tls_root_der: []const u8,
) !void {
    const get_mode = std.mem.eql(u8, args[1], "get");
    const discover_mode = std.mem.eql(u8, args[1], "discover");
    const fetch_mode = std.mem.eql(u8, args[1], "fetch");
    const resume_mode = std.mem.eql(u8, args[1], "resume");
    const tracker_seed_mode = std.mem.eql(u8, args[1], "seed-trackers");
    const seed_mode = std.mem.eql(u8, args[1], "seed") or tracker_seed_mode;
    const command_mode = fetch_mode or seed_mode or resume_mode or discover_mode or get_mode;
    if (command_mode and args.len != 5 and args.len != 6 and
        !(seed_mode and args.len == 7) and !(tracker_seed_mode and args.len == 8))
    {
        return error.InvalidArguments;
    }
    const source_index: usize = if (command_mode) 2 else 1;
    const source = try read_source(arena, io, args[source_index]);
    const node_capacity = @min(source.len / 2 + 2, nodes_len_max);
    const node_buffer = try arena.alloc(zigtorrent.bencode.Node, node_capacity);

    const files = try arena.alloc(zigtorrent.torrent.File, node_capacity);
    const path_components = try arena.alloc(zigtorrent.bencode.Span, node_capacity);
    const torrent = zigtorrent.torrent.parse(source, .{
        .nodes = node_buffer,
        .files = files,
        .path_components = path_components,
    }) catch |err| {
        try stdout_writer.print("torrent error: {s}\n", .{@errorName(err)});
        try stdout_writer.flush();
        return err;
    };

    if (fetch_mode or resume_mode) {
        const workspace = try arena.create(zigtorrent.tcp.Workspace);
        try zigtorrent.tcp.fetch(io, torrent, .{
            .address = try Io.net.IpAddress.parseLiteral(args[3]),
            .output_path = args[4],
            .resume_existing = resume_mode,
            .timeout_ms = if (args.len >= 6) try std.fmt.parseInt(u32, args[5], 10) else 30000,
        }, workspace);
    }
    if (seed_mode) try seed_torrent(arena, io, torrent, args, stdout_writer, .{
        .announce_trackers = tracker_seed_mode,
        .tls_root_der = tls_root_der,
    });
    if (get_mode) {
        try zigtorrent.download.get(io, torrent, .{
            .tracker_address = try Io.net.IpAddress.parseLiteral(args[3]),
            .output_path = args[4],
            .timeout_ms = if (args.len >= 6) try std.fmt.parseInt(u32, args[5], 10) else 30000,
        });
    }
    if (discover_mode) try discover_torrent(io, torrent, args, stdout_writer);
    try print_torrent_summary(torrent, stdout_writer);
}

const SeedOptions = struct { announce_trackers: bool, tls_root_der: []const u8 };

fn announce_interval_s_min(args: []const []const u8) !u32 {
    if (args.len < 8) return zigtorrent.tracker_announcer.announce_interval_s_min_default;
    return std.fmt.parseInt(u32, args[7], 10);
}

fn seed_torrent(
    arena: std.mem.Allocator,
    io: Io,
    torrent: zigtorrent.torrent.Torrent,
    args: []const []const u8,
    writer: *Io.Writer,
    options: SeedOptions,
) !void {
    const workspace = try arena.create(zigtorrent.seed.Workspace);
    var monitor: zigtorrent.seed_monitor.Monitor = .{};
    const result = zigtorrent.seed.serve_with_workspace(io, torrent, .{
        .address = try Io.net.IpAddress.parseLiteral(args[3]),
        .source_path = args[4],
        .announce_trackers = options.announce_trackers,
        .tls_root_der = options.tls_root_der,
        .status = writer,
        .monitor = &monitor,
        .peer_failed = peer_report.peer_failed,
        .connections_limit = if (args.len >= 7) try std.fmt.parseInt(u16, args[6], 10) else 1,
        .timeout_ms = if (args.len >= 6) try std.fmt.parseInt(u32, args[5], 10) else 30000,
        .tracker_policy = .{ .announce_interval_s_min = try announce_interval_s_min(args) },
    }, workspace);
    if (options.announce_trackers) {
        const tracker = monitor.tracker.snapshot();
        try writer.print("tracker: {s}, announces: {d}, failures: {d}, error: {s}\n", .{
            @tagName(tracker.phase), tracker.announces, tracker.failures, tracker.error_name,
        });
        try writer.flush();
    }
    try result;
}

fn discover_torrent(
    io: Io,
    torrent: zigtorrent.torrent.Torrent,
    args: []const []const u8,
    writer: *Io.Writer,
) !void {
    var packet: [4096]u8 = undefined;
    var peers: [128]zigtorrent.tracker_udp.Peer = undefined;
    var random: [zigtorrent.peer_id.random_bytes_len]u8 = undefined;
    io.random(&random);
    const peer_id = try zigtorrent.peer_id.generate(.{ .random = random });
    const response = try zigtorrent.tracker_udp_client.discover(io, .{
        .address = try Io.net.IpAddress.parseLiteral(args[3]),
        .info_hash = torrent.info_hash,
        .peer_id = peer_id,
        .left_bytes = torrent.length_bytes,
        .port = try std.fmt.parseInt(u16, args[4], 10),
        .num_want = peers.len,
        .timeout_ms = if (args.len == 6) try std.fmt.parseInt(u32, args[5], 10) else 30000,
    }, .{ .packet = &packet, .peers = &peers });
    if (response == .failure) return error.TrackerFailure;
    try writer.print("interval: {d} seconds\n", .{response.success.interval_seconds});
    for (response.success.peers) |peer| {
        try writer.print("peer: {f}\n", .{zigtorrent.tracker_udp_client.peer_address(peer)});
    }
    try writer.flush();
}

test "main: validated torrent summary includes hexadecimal info hash" {
    var nodes: [32]zigtorrent.bencode.Node = undefined;
    const source = "d8:announce1:x4:infod6:lengthi1e4:name1:x" ++
        "12:piece lengthi4e6:pieces20:01234567890123456789ee";
    var files: [1]zigtorrent.torrent.File = undefined;
    var path_components: [1]zigtorrent.bencode.Span = undefined;
    const torrent = try zigtorrent.torrent.parse(source, .{
        .nodes = &nodes,
        .files = &files,
        .path_components = &path_components,
    });
    var out_buffer: [256]u8 = undefined;
    var writer: Io.Writer = .fixed(&out_buffer);
    try print_torrent_summary(torrent, &writer);
    try std.testing.expectEqualStrings(
        "name: x\ntotal length: 1 bytes\npiece length: 4 bytes\npieces: 1\n" ++
            "info hash: dbc299353a9b7bf3fa287737dd9d7cc40b19bb8c\n",
        writer.buffered(),
    );
}

test {
    _ = transport_cli;
    _ = create_cli;
}
