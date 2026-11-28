const std = @import("std");
const webseed = @import("webseed/root.zig");
const Io = std.Io;

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 5) return error.InvalidArguments;
    const parsed = try webseed.client.url.parse(args[1]);
    const address = try Io.net.IpAddress.parseLiteral(args[2]);
    const workspace = try init.arena.allocator().create(webseed.client.Workspace);
    const timeout_ms = try std.fmt.parseInt(u32, args[4], 10);
    if (timeout_ms == 0 or timeout_ms > 60000) return error.InvalidTimeout;
    const finish = Io.Clock.awake.now(init.io).nanoseconds +
        @as(i96, timeout_ms) * std.time.ns_per_ms;
    var bytes: [3]u8 = undefined;
    webseed.client.fetch(init.io, .{
        .address = address,
        .url = parsed,
        .range = .{ .start = 2, .length = 3, .total = 8 },
        .deadline = .{ .clock = .awake, .raw = .fromNanoseconds(finish) },
        .tls_root_der = @embedFile("crypto/testing/tls_profiles/p256/root.der"),
    }, workspace, &bytes) catch |err| {
        if (std.mem.eql(u8, args[3], @errorName(err))) return;
        return err;
    };
    if (!std.mem.eql(u8, args[3], "ok")) return error.UnexpectedSuccess;
    if (!std.mem.eql(u8, &bytes, "cde")) return error.BodyMismatch;
}
