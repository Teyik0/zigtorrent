const std = @import("std");
const builtin = @import("builtin");
const lazy_memory = @import("lazy_memory.zig");

const margin_bytes = 16 * 1024;
const pages_max = 256;
const supported = builtin.os.tag.isDarwin() and !builtin.single_threaded;

extern "c" fn pthread_get_stackaddr_np(thread: std.c.pthread_t) ?*anyopaque;
extern "c" fn pthread_get_stacksize_np(thread: std.c.pthread_t) usize;

const Range = struct { start: usize, end: usize };

pub noinline fn release_unused() void {
    if (comptime !supported) return;
    const range = unused_range(@frameAddress()) orelse return;
    if (!any_resident(range)) return;
    const bytes: [*]u8 = @ptrFromInt(range.start);
    lazy_memory.discard(bytes[0 .. range.end - range.start]);
}

fn unused_range(frame_address: usize) ?Range {
    const thread = std.c.pthread_self();
    const top = @intFromPtr(pthread_get_stackaddr_np(thread) orelse return null);
    const size = pthread_get_stacksize_np(thread);
    const page = std.heap.pageSize();
    if (size <= page or top < size) return null;
    if (frame_address > top or frame_address < top - size) return null;
    const low = std.mem.alignForward(usize, top - size + page, page);
    if (frame_address < low + margin_bytes) return null;
    const end = std.mem.alignBackward(usize, frame_address - margin_bytes, page);
    const start = @max(low, end -| pages_max * page);
    if (end <= start) return null;
    return .{ .start = start, .end = end };
}

fn any_resident(range: Range) bool {
    var flags: [pages_max]u8 = undefined;
    const page = std.heap.pageSize();
    const pages = (range.end - range.start) / page;
    std.debug.assert(pages <= pages_max);
    const status = std.c.mincore(@ptrFromInt(range.start), range.end - range.start, &flags);
    if (status != 0) return false;
    for (flags[0..pages]) |flag| if (flag & 1 != 0) return true;
    return false;
}

const DeepTask = struct {
    resident_before: bool = false,
    resident_after: bool = true,

    fn run(self: *DeepTask) void {
        touch_deep();
        const range = unused_range(@frameAddress()) orelse return;
        self.resident_before = any_resident(range);
        release_unused();
        self.resident_after = any_resident(range);
    }

    noinline fn touch_deep() void {
        var scratch: [256 * 1024]u8 = undefined;
        @memset(@as([]volatile u8, &scratch), 7);
    }
};

test "stack trim: pages a finished deep call dirtied leave the thread stack" {
    if (comptime !supported) return error.SkipZigTest;
    var task: DeepTask = .{};
    const thread = try std.Thread.spawn(.{ .stack_size = 1024 * 1024 }, DeepTask.run, .{&task});
    thread.join();
    try std.testing.expect(task.resident_before);
    try std.testing.expect(!task.resident_after);
}
