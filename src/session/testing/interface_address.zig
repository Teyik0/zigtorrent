const std = @import("std");
const lsd_interfaces = @import("../../lsd/interfaces.zig");
const Network = @import("../../lsd/policy.zig").Network;
const Io = std.Io;

const networks_max = 64;

pub fn first_ip4(io: Io) !Io.net.IpAddress {
    const buffer = try std.testing.allocator.alloc(u8, lsd_interfaces.bytes_max);
    defer std.testing.allocator.free(buffer);
    var storage: [networks_max]Network = undefined;
    for (try lsd_interfaces.discover(io, buffer, &storage)) |network| {
        if (network.address != .ip4) continue;
        var address = network.address;
        address.setPort(0);
        return address;
    }
    return error.SkipZigTest;
}
