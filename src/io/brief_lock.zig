const std = @import("std");
const testing_io = @import("testing.zig").io();
const Io = std.Io;

const spins_max = 200;

pub fn lock(mutex: *Io.Mutex, io: Io) Io.Cancelable!void {
    if (!try_spinning(mutex)) return mutex.lock(io);
}

pub fn lock_uncancelable(mutex: *Io.Mutex, io: Io) void {
    if (!try_spinning(mutex)) mutex.lockUncancelable(io);
}

fn try_spinning(mutex: *Io.Mutex) bool {
    for (0..spins_max) |_| {
        if (mutex.state.load(.monotonic) == .unlocked and mutex.tryLock()) return true;
        std.atomic.spinLoopHint();
    }
    return false;
}

const Tally = struct {
    mutex: Io.Mutex = .init,
    count: u32 = 0,

    fn run(self: *Tally, io: Io, cancelable: bool) Io.Cancelable!void {
        for (0..20000) |_| {
            if (cancelable) try lock(&self.mutex, io) else lock_uncancelable(&self.mutex, io);
            defer self.mutex.unlock(io);
            self.count += 1;
        }
    }
};

test "brief lock: contending threads never enter together" {
    const io = testing_io;
    var tally: Tally = .{};
    var workers: [4]Io.Future(Io.Cancelable!void) = undefined;
    for (&workers, 0..) |*worker, index|
        worker.* = try io.concurrent(Tally.run, .{ &tally, io, index % 2 == 0 });
    for (&workers) |*worker| try worker.await(io);
    try std.testing.expectEqual(@as(u32, 4 * 20000), tally.count);
}

test "brief lock: a long hold puts the waiter to sleep until the unlock" {
    const io = testing_io;
    var tally: Tally = .{};
    lock_uncancelable(&tally.mutex, io);
    var worker = try io.concurrent(Tally.run, .{ &tally, io, true });
    try io.sleep(.fromMilliseconds(5), .awake);
    const held_count = tally.count;
    tally.mutex.unlock(io);
    try worker.await(io);
    try std.testing.expectEqual(@as(u32, 0), held_count);
    try std.testing.expectEqual(@as(u32, 20000), tally.count);
}
