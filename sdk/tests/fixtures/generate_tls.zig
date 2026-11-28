const std = @import("std");
const fixtures = @import("certificate_fixtures");

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    try write(io, "root.der", .{
        .subject = "root",
        .issuer = "root",
        .is_ca = true,
        .path_len = 1,
        .key_usage = 32,
        .subject_seed = @splat(1),
        .issuer_seed = @splat(1),
    });
    try write(io, "wrong_root.der", .{
        .subject = "root",
        .issuer = "root",
        .is_ca = true,
        .path_len = 1,
        .key_usage = 32,
        .subject_seed = @splat(9),
        .issuer_seed = @splat(9),
    });
    try write(io, "issuer.der", .{
        .subject = "issuer",
        .issuer = "root",
        .subject_seed = @splat(2),
        .issuer_seed = @splat(1),
        .is_ca = true,
        .path_len = 0,
        .key_usage = 32,
    });
    var leaf: fixtures.Options = .{
        .subject = "localhost",
        .issuer = "issuer",
        .subject_seed = @splat(3),
        .issuer_seed = @splat(2),
        .key_usage = 1,
        .server_auth = true,
        .ip_address = "\x7f\x00\x00\x01",
    };
    try write(io, "leaf.der", leaf);
    leaf.ip_address = "\x7f\x00\x00\x02";
    try write(io, "wrong_host.der", leaf);
}

fn write(io: std.Io, name: []const u8, options: fixtures.Options) !void {
    var bytes: [fixtures.bytes_max]u8 = undefined;
    var path: [256]u8 = undefined;
    const target = try std.fmt.bufPrint(&path, "sdk/tests/fixtures/{s}", .{name});
    try std.Io.Dir.cwd().writeFile(io, .{
        .sub_path = target,
        .data = try fixtures.create(options, &bytes),
    });
}
