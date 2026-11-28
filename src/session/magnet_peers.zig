const std = @import("std");
const Io = std.Io;
const magnet_module = @import("../torrent/magnet.zig");
const endpoint = @import("../net/endpoint.zig");

pub const peers_max = 64;
const peer_key = "x.pe";

pub fn literal_peers(
    magnet: magnet_module.Magnet,
    output: []Io.net.IpAddress,
) []Io.net.IpAddress {
    var count: usize = 0;
    for (magnet.parameters) |parameter| {
        if (count == output.len) break;
        if (!std.mem.eql(u8, magnet.text(parameter.key), peer_key)) continue;
        const parsed = endpoint.parse(magnet.text(parameter.value)) catch continue;
        const address = parsed.literal orelse continue;
        if (contains(output[0..count], address)) continue;
        output[count] = address;
        count += 1;
    }
    return output[0..count];
}

fn contains(known: []const Io.net.IpAddress, address: Io.net.IpAddress) bool {
    for (known) |previous| if (previous.eql(&address)) return true;
    return false;
}

const test_topic = "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567";

test "magnet peers: literal x.pe peers are kept once and hostile values are skipped" {
    var parameters: [16]magnet_module.Parameter = undefined;
    var decoded: [512]u8 = undefined;
    const magnet = try magnet_module.parse(test_topic ++
        "&x.pe=127.0.0.1:6881&x.pe=127.0.0.1:6881&x.pe=%5B::1%5D:6882" ++
        "&x.pe=peer.example:6883&x.pe=bad/name:1&x.pe=127.0.0.1:0&tr=udp://t:1", .{
        .parameters = &parameters,
        .decoded = &decoded,
    });
    var output: [peers_max]Io.net.IpAddress = undefined;
    const peers = literal_peers(magnet, &output);
    try std.testing.expectEqual(@as(usize, 2), peers.len);
    try std.testing.expectEqual(@as(u16, 6881), peers[0].getPort());
    try std.testing.expect(peers[1] == .ip6);
    try std.testing.expectEqual(@as(u16, 6882), peers[1].getPort());
}

test "magnet peers: output capacity bounds the copied peers" {
    var parameters: [16]magnet_module.Parameter = undefined;
    var decoded: [512]u8 = undefined;
    const magnet = try magnet_module.parse(test_topic ++
        "&x.pe=127.0.0.1:1&x.pe=127.0.0.1:2&x.pe=127.0.0.1:3", .{
        .parameters = &parameters,
        .decoded = &decoded,
    });
    var output: [2]Io.net.IpAddress = undefined;
    try std.testing.expectEqual(@as(usize, 2), literal_peers(magnet, &output).len);
    const empty = try magnet_module.parse(test_topic, .{
        .parameters = &parameters,
        .decoded = &decoded,
    });
    try std.testing.expectEqual(@as(usize, 0), literal_peers(empty, &output).len);
}
