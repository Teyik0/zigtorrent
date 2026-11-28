const std = @import("std");
const builtin = @import("builtin");

pub const threads_reserved_host = 64;
pub const threads_unbounded: u32 = std.math.maxInt(u32);

const proc_pid_task_info = 4;

const ProcTaskInfo = extern struct {
    virtual_size: u64,
    resident_size: u64,
    total_user: u64,
    total_system: u64,
    threads_user: u64,
    threads_system: u64,
    policy: i32,
    faults: i32,
    pageins: i32,
    cow_faults: i32,
    messages_sent: i32,
    messages_received: i32,
    syscalls_mach: i32,
    syscalls_unix: i32,
    csw: i32,
    threadnum: i32,
    numrunning: i32,
    priority: i32,
};

comptime {
    std.debug.assert(@sizeOf(ProcTaskInfo) == 96);
    std.debug.assert(@offsetOf(ProcTaskInfo, "threadnum") == 84);
}

extern "c" fn proc_pidinfo(
    pid: c_int,
    flavor: c_int,
    arg: u64,
    buffer: ?*anyopaque,
    buffer_size: c_int,
) c_int;

pub const Budget = struct {
    threads_per_process_max: u32,
    threads_in_use: u32,

    pub fn available(self: Budget) u32 {
        if (self.threads_per_process_max == threads_unbounded) return threads_unbounded;
        return self.threads_per_process_max -| self.threads_in_use -| threads_reserved_host;
    }
};

var reserved_threads: std.atomic.Value(u32) = .init(0);
var live_threads: std.atomic.Value(u32) = .init(0);

pub fn reserve(count: u32) void {
    _ = reserved_threads.fetchAdd(count, .acq_rel);
}

pub fn release(count: u32) void {
    const previous = reserved_threads.fetchSub(count, .acq_rel);
    std.debug.assert(previous >= count);
}

pub fn publish(published: *std.atomic.Value(u32), live: u32) void {
    const previous = published.swap(live, .acq_rel);
    _ = live_threads.fetchAdd(live -% previous, .acq_rel);
}

fn uncommitted() u32 {
    const live: i32 = @bitCast(live_threads.load(.acquire));
    return reserved_threads.load(.acquire) -| @as(u32, @intCast(@max(live, 0)));
}

pub fn current() Budget {
    if (comptime builtin.os.tag.isDarwin()) {
        var budget = darwin_budget();
        budget.threads_in_use +|= uncommitted();
        return budget;
    }
    return .{ .threads_per_process_max = threads_unbounded, .threads_in_use = 0 };
}

fn darwin_budget() Budget {
    var limit: c_int = 0;
    var limit_len: usize = @sizeOf(c_int);
    const status = std.c.sysctlbyname("kern.num_taskthreads", &limit, &limit_len, null, 0);
    if (status != 0 or limit <= 0) {
        return .{ .threads_per_process_max = threads_unbounded, .threads_in_use = 0 };
    }
    var info: ProcTaskInfo = std.mem.zeroes(ProcTaskInfo);
    const info_len: c_int = @sizeOf(ProcTaskInfo);
    const written = proc_pidinfo(std.c.getpid(), proc_pid_task_info, 0, &info, info_len);
    const in_use: u32 = if (written == @sizeOf(ProcTaskInfo) and info.threadnum > 0)
        @intCast(info.threadnum)
    else
        0;
    return .{ .threads_per_process_max = @intCast(limit), .threads_in_use = in_use };
}

test "thread budget: available threads leave the host reserve and current threads" {
    const budget: Budget = .{ .threads_per_process_max = 2048, .threads_in_use = 20 };
    try std.testing.expectEqual(@as(u32, 2048 - 20 - threads_reserved_host), budget.available());
    const exhausted: Budget = .{ .threads_per_process_max = 64, .threads_in_use = 30 };
    try std.testing.expectEqual(@as(u32, 0), exhausted.available());
    const open: Budget = .{ .threads_per_process_max = threads_unbounded, .threads_in_use = 9 };
    try std.testing.expectEqual(threads_unbounded, open.available());
}

test "thread budget: the host report counts the calling thread" {
    const budget = current();
    if (budget.threads_per_process_max == threads_unbounded) return;
    try std.testing.expect(budget.threads_in_use >= 1);
    try std.testing.expect(budget.threads_in_use < budget.threads_per_process_max);
}
