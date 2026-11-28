comptime {
    _ = @import("net/dtls/keys.zig");
    _ = @import("net/dtls/record.zig");
    _ = @import("net/dtls/fragments.zig");
    _ = @import("net/dtls/flight.zig");
    _ = @import("net/dtls/identity.zig");
    _ = @import("net/dtls/handshake.zig");
    _ = @import("net/dtls/exchange.zig");
    _ = @import("net/dtls/client.zig");
    _ = @import("net/dtls/server_handshake.zig");
    _ = @import("net/dtls/server.zig");
}

test "DTLS bounded primitives imports" {
    _ = @import("net/dtls/root.zig");
}
