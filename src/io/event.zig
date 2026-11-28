const std = @import("std");
const Io = std.Io;

pub fn rearm(event: *Io.Event) void {
    _ = @atomicRmw(Io.Event, event, .Xchg, .unset, .acquire);
}
