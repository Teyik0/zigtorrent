const std = @import("std");
const zt = @import("zigtorrent");

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 2) return error.InvalidArguments;
    const file = try std.Io.Dir.cwd().openFile(io, args[1], .{ .allow_directory = false });
    defer file.close(io);
    if ((try file.stat(io)).kind != .file) return error.InvalidFileKind;
    var source: [1024 * 1024 + 1]u8 = undefined;
    const length = try file.readPositionalAll(io, &source, 0);
    if (length == source.len) return error.SourceTooLarge;
    var nodes: [65536]zt.bencode.Node = undefined;
    var files: [4096]zt.torrent.File = undefined;
    var paths: [16384]zt.bencode.Span = undefined;
    var output: [1024]u8 = undefined;
    var writer = std.Io.File.stdout().writer(io, &output);
    const v1 = zt.torrent.parse(source[0..length], .{
        .nodes = &nodes,
        .files = &files,
        .path_components = &paths,
    }) catch |v1_error| {
        var v2_files: [4096]zt.torrent_v2.File = undefined;
        const v2 = zt.torrent_v2.parse(source[0..length], .{
            .nodes = &nodes,
            .files = &v2_files,
            .path_components = &paths,
        }) catch |v2_error| {
            try writer.interface.print(
                "{{\"accepted\":false,\"v1_error\":\"{s}\",\"v2_error\":\"{s}\"}}\n",
                .{ @errorName(v1_error), @errorName(v2_error) },
            );
            try writer.interface.flush();
            return;
        };
        try writer.interface.print(
            "{{\"accepted\":true,\"format\":\"v2-or-hybrid\",\"length_bytes\":\"{d}\"}}\n",
            .{v2.length_bytes},
        );
        try writer.interface.flush();
        return;
    };
    try writer.interface.print(
        "{{\"accepted\":true,\"format\":\"v1\",\"length_bytes\":\"{d}\"}}\n",
        .{v1.length_bytes},
    );
    try writer.interface.flush();
}
