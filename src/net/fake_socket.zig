const std = @import("std");

pub const Handle = std.Io.net.Socket.Handle;

pub fn handle(value: u32) Handle {
    std.debug.assert(value != 0);
    std.debug.assert(value <= std.math.maxInt(i32));
    return switch (@typeInfo(Handle)) {
        .pointer => @ptrFromInt(value),
        .int => @intCast(value),
        else => @compileError("unsupported socket handle type"),
    };
}

pub fn unused() Handle {
    return handle(std.math.maxInt(i32));
}

test "fake socket: handles are distinct and never null" {
    try std.testing.expect(handle(25) != handle(26));
    try std.testing.expect(unused() != handle(1));
}
