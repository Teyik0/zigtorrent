const std = @import("std");

pub const entries_max = 16;
pub const active_checking_max = entries_max;
pub const active_checking_default = 1;

pub const State = enum(u8) { queued, checking };

pub const Entry = struct {
    handle: u32,
    priority: u8,
    sequence: u64,
    paused: bool = false,
    state: State = .queued,
};

pub const Position = struct {
    state: State,
    position: u32,
    priority: u8,
    paused: bool,
};

pub const Queue = struct {
    entries_inline: [entries_max]Entry = undefined,
    entries: []Entry = &.{},
    len: u32 = 0,
    sequence: u64 = 0,
    active_checking_max: u8 = active_checking_default,

    pub fn attach(self: *Queue, storage: []Entry) void {
        std.debug.assert(self.len == 0);
        self.entries = storage;
    }

    fn capacity(self: *const Queue) usize {
        return if (self.entries.len != 0) self.entries.len else entries_max;
    }

    fn table(self: *Queue) []Entry {
        return if (self.entries.len != 0) self.entries else &self.entries_inline;
    }

    fn view(self: *const Queue) []const Entry {
        const storage = if (self.entries.len != 0) self.entries else &self.entries_inline;
        return storage[0..self.len];
    }

    pub fn set_active_checking(self: *Queue, limit: u8) !void {
        if (limit == 0 or limit > active_checking_max) return error.InvalidCheckQueueLimit;
        self.active_checking_max = limit;
    }

    pub fn enqueue(self: *Queue, handle: u32, priority: u8) !void {
        std.debug.assert(handle != 0);
        if (self.index_of(handle)) |index| {
            self.table()[index].priority = priority;
            return;
        }
        if (self.len == self.capacity()) return error.CheckQueueFull;
        if (self.sequence == std.math.maxInt(u64)) return error.GenerationExhausted;
        self.sequence += 1;
        self.table()[self.len] = .{
            .handle = handle,
            .priority = priority,
            .sequence = self.sequence,
        };
        self.len += 1;
    }

    pub fn adopt(self: *Queue, handle: u32) !void {
        std.debug.assert(self.index_of(handle) == null);
        try self.enqueue(handle, 0);
        self.table()[self.len - 1].state = .checking;
    }

    pub fn cancel(self: *Queue, handle: u32) bool {
        const index = self.index_of(handle) orelse return false;
        const entries = self.table();
        entries[index] = entries[self.len - 1];
        self.len -= 1;
        return true;
    }

    pub fn set_paused(self: *Queue, handle: u32, paused: bool) !void {
        const index = self.index_of(handle) orelse return error.CheckNotQueued;
        self.table()[index].paused = paused;
    }

    pub fn requeue(self: *Queue, handle: u32) void {
        const index = self.index_of(handle) orelse return;
        self.table()[index].state = .queued;
    }

    pub fn find(self: *const Queue, handle: u32) ?Entry {
        const index = self.index_of(handle) orelse return null;
        return self.view()[index];
    }

    pub fn position(self: *const Queue, handle: u32) ?Position {
        const index = self.index_of(handle) orelse return null;
        const entry = self.view()[index];
        var ahead: u32 = 0;
        for (self.view()) |other| {
            if (other.handle == handle) continue;
            if (other.state == .checking and entry.state == .queued) {
                ahead += 1;
            } else if (other.state == entry.state and before(other, entry)) ahead += 1;
        }
        return .{
            .state = entry.state,
            .position = ahead,
            .priority = entry.priority,
            .paused = entry.paused,
        };
    }

    pub fn next_ready(self: *Queue) ?u32 {
        if (self.checking_count() >= self.active_checking_max) return null;
        const entries = self.table()[0..self.len];
        var best: ?usize = null;
        for (entries, 0..) |entry, index| {
            if (entry.state != .queued or entry.paused) continue;
            if (best == null or before(entry, entries[best.?])) best = index;
        }
        const index = best orelse return null;
        entries[index].state = .checking;
        return entries[index].handle;
    }

    pub fn checking(self: *const Queue, output: []u32) []const u32 {
        var length: usize = 0;
        for (self.view()) |entry| {
            if (entry.state != .checking or length == output.len) continue;
            output[length] = entry.handle;
            length += 1;
        }
        return output[0..length];
    }

    pub fn checking_count(self: *const Queue) u32 {
        var count: u32 = 0;
        for (self.view()) |entry| count += @intFromBool(entry.state == .checking);
        return count;
    }

    fn index_of(self: *const Queue, handle: u32) ?usize {
        for (self.view(), 0..) |entry, index|
            if (entry.handle == handle) return index;
        return null;
    }
};

fn before(left: Entry, right: Entry) bool {
    if (left.priority != right.priority) return left.priority > right.priority;
    return left.sequence < right.sequence;
}

test "check queue: priority then FIFO order with bounded active checks" {
    var queue: Queue = .{};
    try queue.enqueue(1, 0);
    try queue.enqueue(2, 5);
    try queue.enqueue(3, 0);
    try std.testing.expectEqual(@as(u32, 0), queue.position(2).?.position);
    try std.testing.expectEqual(@as(u32, 2), queue.position(3).?.position);
    try std.testing.expectEqual(@as(?u32, 2), queue.next_ready());
    try std.testing.expectEqual(@as(?u32, null), queue.next_ready());
    try std.testing.expectEqual(State.checking, queue.position(2).?.state);
    try std.testing.expectEqual(@as(u32, 1), queue.position(1).?.position);
    try std.testing.expect(queue.cancel(2));
    try std.testing.expectEqual(@as(?u32, 1), queue.next_ready());
    try queue.set_active_checking(2);
    try std.testing.expectEqual(@as(?u32, 3), queue.next_ready());
    var output: [4]u32 = undefined;
    try std.testing.expectEqual(@as(usize, 2), queue.checking(&output).len);
}

test "check queue: paused entries are skipped and requeue updates priority" {
    var queue: Queue = .{};
    try queue.enqueue(7, 1);
    try queue.enqueue(8, 1);
    try queue.set_paused(7, true);
    try std.testing.expectEqual(@as(?u32, 8), queue.next_ready());
    try std.testing.expect(queue.cancel(8));
    try std.testing.expectEqual(@as(?u32, null), queue.next_ready());
    try queue.set_paused(7, false);
    try queue.enqueue(7, 9);
    try std.testing.expectEqual(@as(u8, 9), queue.position(7).?.priority);
    try std.testing.expectEqual(@as(?u32, 7), queue.next_ready());
    try std.testing.expectError(error.CheckNotQueued, queue.set_paused(99, true));
    try std.testing.expect(!queue.cancel(99));
}

test "check queue: a requeued check keeps its place ahead of later requests" {
    var queue: Queue = .{};
    try queue.enqueue(1, 0);
    try queue.enqueue(2, 0);
    try std.testing.expectEqual(@as(?u32, 1), queue.next_ready());
    queue.requeue(1);
    queue.requeue(99);
    try std.testing.expectEqual(State.queued, queue.find(1).?.state);
    try std.testing.expect(queue.find(99) == null);
    try std.testing.expectEqual(@as(?u32, 1), queue.next_ready());
}

test "check queue: capacity and limit errors are explicit" {
    var queue: Queue = .{};
    for (1..entries_max + 1) |handle| try queue.enqueue(@intCast(handle), 0);
    try std.testing.expectError(error.CheckQueueFull, queue.enqueue(100, 0));
    try std.testing.expectError(error.InvalidCheckQueueLimit, queue.set_active_checking(0));
    try std.testing.expectError(
        error.InvalidCheckQueueLimit,
        queue.set_active_checking(entries_max + 1),
    );
}

test "check queue: an adopted check is already running and ignores the active limit" {
    var queue: Queue = .{};
    try queue.enqueue(1, 0);
    try std.testing.expectEqual(@as(?u32, 1), queue.next_ready());
    try queue.adopt(2);
    try std.testing.expectEqual(@as(u32, 2), queue.checking_count());
    const position = queue.position(2).?;
    try std.testing.expectEqual(State.checking, position.state);
    try std.testing.expect(queue.next_ready() == null);
    try std.testing.expect(queue.cancel(2));
}

test "check queue: adopted checks beyond 255 are counted and listed" {
    var storage: [300]Entry = undefined;
    var queue: Queue = .{};
    queue.attach(&storage);
    for (1..storage.len + 1) |handle| try queue.adopt(@intCast(handle));
    try std.testing.expectEqual(@as(u32, storage.len), queue.checking_count());
    var output: [storage.len]u32 = undefined;
    try std.testing.expectEqual(storage.len, queue.checking(&output).len);
    try std.testing.expect(queue.next_ready() == null);
}
