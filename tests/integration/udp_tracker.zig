const std = @import("std");
const Io = std.Io;
const network = @import("network.zig");
const fixture = @import("fixture.zig");
const peer = @import("tcp_peer.zig");

pub fn serve(
    io: Io,
    socket: *Io.net.Socket,
    ports: []const u16,
    records: []peer.Observations,
    data: *const fixture.Fixture,
) !void {
    const timeout = network.deadline(io, 5000);
    var packet: [128]u8 = undefined;
    const connect = try socket.receiveTimeout(io, &packet, timeout);
    try std.testing.expectEqual(@as(usize, 16), connect.data.len);
    try std.testing.expectEqual(@as(u64, 0x41727101980), std.mem.readInt(u64, packet[0..8], .big));
    try std.testing.expectEqual(@as(u32, 0), std.mem.readInt(u32, packet[8..12], .big));
    var response: [128]u8 = @splat(0);
    @memcpy(response[4..8], packet[12..16]);
    std.mem.writeInt(u64, response[8..16], 123, .big);
    try socket.sendTimeout(io, &connect.from, response[0..16], timeout);
    const announce = try socket.receiveTimeout(io, &packet, timeout);
    try std.testing.expectEqual(@as(usize, 98), announce.data.len);
    try std.testing.expectEqual(@as(u64, 123), std.mem.readInt(u64, packet[0..8], .big));
    try std.testing.expectEqual(@as(u32, 1), std.mem.readInt(u32, packet[8..12], .big));
    try std.testing.expectEqualSlices(u8, &data.info_hash, packet[16..36]);
    try std.testing.expect(std.mem.readInt(u16, packet[96..98], .big) != 0);
    for (records) |*record| {
        record.identity = packet[36..56].*;
        record.ready.set(io);
    }
    std.mem.writeInt(u32, response[0..4], 1, .big);
    @memcpy(response[4..8], packet[12..16]);
    std.mem.writeInt(u32, response[8..12], 1800, .big);
    std.mem.writeInt(u32, response[12..16], 1, .big);
    std.mem.writeInt(u32, response[16..20], @intCast(ports.len), .big);
    for (ports, 0..) |port, index| {
        const start = 20 + index * 6;
        @memcpy(response[start..][0..4], &[_]u8{ 127, 0, 0, 1 });
        std.mem.writeInt(u16, response[start + 4 ..][0..2], port, .big);
    }
    try socket.sendTimeout(io, &announce.from, response[0 .. 20 + ports.len * 6], timeout);
}
