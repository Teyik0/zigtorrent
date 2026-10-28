const std = @import("std");
const Io = std.Io;
const zigtorrent = @import("zigtorrent");

const source_bytes_max: usize = 1 << 20;
const nodes_len_max: usize = 64 * 1024;
const read_buffer_len: usize = 4096;

fn print_usage(writer: *Io.Writer) Io.Writer.Error!void {
    try writer.print("usage: zigtorrent <torrent-file>\n", .{});
    try writer.flush();
}

fn print_diagnostic(writer: *Io.Writer, err: zigtorrent.bencode.ParseError, diagnostic: ?zigtorrent.bencode.Diagnostic) Io.Writer.Error!void {
    const offset: u32 = if (diagnostic) |d| d.offset else 0;
    try writer.print("parse error {s} at byte {d}\n", .{ @errorName(err), offset });
    try writer.flush();
}

fn print_string_value(tree: zigtorrent.bencode.Tree, node_index: zigtorrent.bencode.NodeIndex, name: []const u8, writer: *Io.Writer) !void {
    const node = tree.get_node(node_index) orelse return;
    const bytes = tree.bytes(node.data.string) orelse return;
    try writer.print("{s}: {s}\n", .{ name, bytes });
}

fn print_integer_value(tree: zigtorrent.bencode.Tree, node_index: zigtorrent.bencode.NodeIndex, name: []const u8, writer: *Io.Writer) !void {
    const node = tree.get_node(node_index) orelse return;
    try writer.print("{s}: {d}\n", .{ name, node.data.integer });
}

fn total_length(tree: zigtorrent.bencode.Tree, info_index: zigtorrent.bencode.NodeIndex) i64 {
    if (tree.get(info_index, "length")) |length_index| {
        const node = tree.get_node(length_index) orelse return 0;
        return node.data.integer;
    }
    const files_index = tree.get(info_index, "files") orelse return 0;
    const files = tree.get_node(files_index) orelse return 0;
    var total: i64 = 0;
    var current = files.first_child;
    for (0..files.child_count) |_| {
        const file_node = tree.get_node(current) orelse break;
        if (tree.get(current, "length")) |length_index| {
            if (tree.get_node(length_index)) |length_node| {
                total += length_node.data.integer;
            }
        }
        current = file_node.next_sibling;
    }
    return total;
}

fn print_summary(tree: zigtorrent.bencode.Tree, writer: *Io.Writer) !void {
    if (tree.get(tree.root_index, "announce")) |index| {
        try print_string_value(tree, index, "announce", writer);
    }
    const info_index = tree.get(tree.root_index, "info") orelse {
        try writer.flush();
        return;
    };
    if (tree.get(info_index, "name")) |index| {
        try print_string_value(tree, index, "name", writer);
    }
    if (tree.get(info_index, "piece length")) |index| {
        try print_integer_value(tree, index, "piece length", writer);
    }
    const total = total_length(tree, info_index);
    try writer.print("total length: {d}\n", .{total});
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

    var diagnostic: ?zigtorrent.bencode.Diagnostic = null;
    const tree = zigtorrent.bencode.parse_with_buffer(source, node_buffer, .{
        .diagnostic = &diagnostic,
    }) catch |err| {
        try print_diagnostic(stdout_writer, err, diagnostic);
        return err;
    };

    try stdout_writer.print("parsed {d} nodes from {d} bytes\n", .{ tree.nodes.len, source.len });
    try print_summary(tree, stdout_writer);
}

test "main: bencode integration" {
    var node_buffer: [16]zigtorrent.bencode.Node = undefined;
    const tree = try zigtorrent.bencode.parse_with_buffer("d4:spami42ee", &node_buffer, .{});
    const spam = tree.get(tree.root_index, "spam");
    try std.testing.expect(spam != null);
    try std.testing.expectEqual(@as(i64, 42), tree.get_node(spam.?).?.data.integer);
}

test "main: summary printing walks a single-file torrent" {
    var node_buffer: [64]zigtorrent.bencode.Node = undefined;
    const source = "d8:announce3:foo4:infod6:lengthi1024e4:name4:abcd12:piece lengthi262144eee";
    const tree = try zigtorrent.bencode.parse_with_buffer(source, &node_buffer, .{});

    var out_buffer: [256]u8 = undefined;
    var writer: Io.Writer = .fixed(&out_buffer);
    try print_summary(tree, &writer);

    try std.testing.expectEqualStrings(
        "announce: foo\nname: abcd\npiece length: 262144\ntotal length: 1024\n",
        writer.buffered(),
    );
}

test "main: total length sums multi-file torrents" {
    var node_buffer: [128]zigtorrent.bencode.Node = undefined;
    const source = "d4:infod5:filesl" ++
        "d6:lengthi100e4:pathl3:a.xee" ++
        "d6:lengthi200e4:pathl3:b.xee" ++
        "eee";
    const tree = try zigtorrent.bencode.parse_with_buffer(source, &node_buffer, .{});
    const info_index = tree.get(tree.root_index, "info").?;
    try std.testing.expectEqual(@as(i64, 300), total_length(tree, info_index));
}
