import sys
p="src/session/engine.zig"; t=open(p).read()
t+="""
comptime {
    @setEvalBranchQuota(1_000_000);
    const start = @offsetOf(Slot, "live") + @offsetOf(stream_module.Live, "verified");
    const limit = @sizeOf(ColdSlot) + slot_page_alignment;
    @compileError(std.fmt.comptimePrint("LAYOUT verified {d} limit {d} spare {d}", .{
        start, limit, @as(i64, limit) - @as(i64, start),
    }));
}
"""
open(p,"w").write(t)
