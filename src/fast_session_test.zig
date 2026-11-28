const std = @import("std");

test {
    std.testing.refAllDecls(@import("session/seed.zig"));
    std.testing.refAllDecls(@import("session/v2_seed.zig"));
}
