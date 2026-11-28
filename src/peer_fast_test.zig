const std = @import("std");

test {
    std.testing.refAllDecls(@import("peer/state.zig"));
    std.testing.refAllDecls(@import("peer/download_machine.zig"));
}
