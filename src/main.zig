const std = @import("std");
const zigtorrent = @import("zigtorrent");
const Io = std.Io;

const source_bytes_max: usize = 1 << 20;
const nodes_len_max: usize = 64 * 1024;
const read_buffer_len: usize = 4096;

fn print_usage(writer: *Io.Writer) Io.Writer.Error!void {
    try writer.print("usage: zigtorrent <torrent-file>\n", .{});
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

pub fn main(init: std.process.Init) !void {
    const arena: std.mem.Allocator = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const io = init.io;

    var stdout_buffer: [1024]u8 = undefined;
    var stdout_file_writer: Io.File.Writer = .init(.stdout(), io, &stdout_buffer);
    const stdout_writer = &stdout_file_writer.interface;

    if (args.len < 2) {
        try print_usage(stdout_writer);
        return error.MissingTorrentPath;
    }

    const source = try read_source(arena, io, args[1]);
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

    try print_torrent_summary(torrent, stdout_writer);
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
