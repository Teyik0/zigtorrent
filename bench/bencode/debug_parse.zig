const std = @import("std");
const zigtorrent = @import("zigtorrent");

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const allocator = init.arena.allocator();
    const args = try init.minimal.args.toSlice(allocator);
    const dir = std.Io.Dir.cwd();
    for (args[1..]) |path| {
        const data = try dir.readFileAlloc(io, path, allocator, .limited(64 * 1024 * 1024));
        var diagnostic: ?zigtorrent.bencode.Diagnostic = null;
        const nodes = try allocator.alloc(zigtorrent.bencode.Node, data.len / 2 + 4096);
        const result = zigtorrent.bencode.parse_with_buffer(data, nodes, .{ .diagnostic = &diagnostic });
        if (result) |tree| {
            std.debug.print("{s}: OK {d} nodes\n", .{ path, tree.nodes.len });
        } else |err| {
            std.debug.print("{s}: err {any} at {d}\n", .{ path, err, diagnostic.?.offset });
            const off = diagnostic.?.offset;
            const begin = if (off > 32) off - 32 else 0;
            std.debug.print("before: {x}\n", .{data[begin..off]});
            std.debug.print("after:  {x}\n", .{data[off..@min(off + 64, data.len)]});
        }
    }
}
