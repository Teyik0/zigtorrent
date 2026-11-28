const std = @import("std");
const certificates = @import("crypto/testing/certificates.zig");

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 2) return error.InvalidArguments;
    const loopback = std.Io.net.Ip6Address.loopback(0);
    var output: [certificates.bytes_max]u8 = undefined;
    const certificate = try certificates.create(.{
        .subject = "localhost",
        .issuer = "issuer",
        .subject_seed = @splat(3),
        .issuer_seed = @splat(2),
        .key_usage = 1,
        .server_auth = true,
        .ip_address = &loopback.bytes,
    }, &output);
    try std.Io.Dir.cwd().writeFile(init.io, .{
        .sub_path = args[1],
        .data = certificate,
    });
}
