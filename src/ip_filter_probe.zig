const std = @import("std");
const filter = @import("net/ip_filter.zig");
const IpAddress = std.Io.net.IpAddress;
const Case = struct { name: []const u8, first: []const u8, last: []const u8 };

const queries = [_][]const u8{
    "192.0.2.1", "::ffff:192.0.2.1", "2001:db8::1", "192.0.3.1",
};
const cases = [_]Case{
    .{ .name = "ipv4_subnet", .first = "192.0.2.0", .last = "192.0.2.255" },
    .{ .name = "ipv6_all", .first = "::", .last = "ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff" },
    .{ .name = "mapped_subnet", .first = "::ffff:192.0.2.0", .last = "::ffff:192.0.2.255" },
    .{
        .name = "ipv6_subnet",
        .first = "2001:db8::",
        .last = "2001:db8:ffff:ffff:ffff:ffff:ffff:ffff",
    },
};

pub fn main(init: std.process.Init) !void {
    var buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(init.io, &buffer);
    const writer = &stdout.interface;
    try writer.writeAll("{\"implementation\":\"zig\",\"cases\":[");
    for (cases, 0..) |value, index| {
        if (index != 0) try writer.writeByte(',');
        try write_case(writer, value);
    }
    try writer.writeAll("]}\n");
    try writer.flush();
}

fn write_case(writer: *std.Io.Writer, value: Case) !void {
    var storage: [1]filter.Range = undefined;
    const range = try filter.Range.addresses(
        try IpAddress.parse(value.first, 0),
        try IpAddress.parse(value.last, 0),
    );
    const table = try filter.compile(&.{range}, &storage);
    try writer.print("{{\"name\":\"{s}\",\"first\":\"{s}\",\"last\":\"{s}\",\"queries\":[", .{
        value.name, value.first, value.last,
    });
    for (queries, 0..) |query, index| {
        if (index != 0) try writer.writeByte(',');
        try writer.print("\"{s}\"", .{query});
    }
    try writer.writeAll("],\"blocked\":[");
    for (queries, 0..) |query, index| {
        if (index != 0) try writer.writeByte(',');
        try writer.writeAll(if (table.contains(try IpAddress.parse(query, 0))) "true" else "false");
    }
    try writer.writeAll("]}");
}
