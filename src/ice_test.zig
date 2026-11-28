comptime {
    _ = @import("net/ice/gather.zig");
    _ = @import("net/ice/socket_gather.zig");
}

test "ICE portable imports" {
    _ = @import("net/ice/agent.zig");
    _ = @import("net/ice/wire.zig");
    _ = @import("net/ice/credentials.zig");
    _ = @import("net/ice/types.zig");
}
