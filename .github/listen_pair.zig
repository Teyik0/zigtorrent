const std = @import("std");
const zt = @import("zigtorrent");
pub fn main(init: std.process.Init) !void {
    const allocator = std.heap.page_allocator;
    var shared: usize = 0;
    var dht: usize = 0;
    for (0..30) |_| {
        const engine = &(try zt.lazy_memory.alloc(allocator, zt.engine.Engine, 1))[0];
        zt.lazy_memory.assign_defaults(allocator, zt.engine.Engine, engine);
        try engine.init_with_options(.{ .network_autostart = true, .dht_system_resolver = false, .active_transfers_max = 2, .transfers_capacity = 2, .transfers_limit = 2 });
        const status = try engine.listen_tcp(.{ .ip4 = .loopback(0) });
        const utp = try engine.listen_utp_snapshot();
        if (utp.address) |address| shared += @intFromBool(address.getPort() == status.address.?.getPort());
        const state = try engine.dht_snapshot();
        dht += @intFromBool(state.ip4_enabled);
        try engine.close();
    }
    std.debug.print("shared uTP port {d}/30, automatic DHT {d}/30\n", .{ shared, dht });
    _ = init.io;
}
