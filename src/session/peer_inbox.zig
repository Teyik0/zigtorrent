const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;

pub const peers_max = 128;
pub const Signal = struct { context: *anyopaque, notify: *const fn (*anyopaque, Io) void };
pub const Record = struct { address: Io.net.IpAddress, revision: u64 };
pub const Records = [peers_max]Record;

pub const Inbox = struct {
    mutex: Io.Mutex = .init,
    records: ?*Records = null,
    length: usize = 0,
    revision: u64 = 0,
    signal: ?Signal = null,
    wake_queued: bool = false,
    watcher: ?*std.atomic.Value(u32) = null,

    pub fn bind(self: *Inbox, records: *Records) void {
        std.debug.assert(self.records == null or self.records == records);
        self.records = records;
    }

    fn stored(self: *const Inbox) []const Record {
        if (self.length == 0) return &.{};
        return self.records.?[0..self.length];
    }

    pub fn push(self: *Inbox, io: Io, address: Io.net.IpAddress) !void {
        if (address.getPort() == 0) return error.InvalidPort;
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        if (self.revision == std.math.maxInt(u64)) return error.GenerationExhausted;
        const records = self.records orelse return error.TooManyPeers;
        const index = self.slot_for(records, address);
        if (index == self.length) self.length += 1;
        self.revision += 1;
        records[index] = .{ .address = address, .revision = self.revision };
        self.notify(io);
        const watcher = self.watcher orelse return;
        _ = watcher.fetchAdd(1, .release);
        io.futexWake(u32, &watcher.raw, std.math.maxInt(u32));
    }

    pub fn watch(self: *Inbox, io: Io, watcher: *std.atomic.Value(u32)) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        std.debug.assert(self.watcher == null);
        self.watcher = watcher;
    }

    pub fn unwatch(self: *Inbox, io: Io, watcher: *std.atomic.Value(u32)) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        std.debug.assert(self.watcher == watcher);
        self.watcher = null;
    }

    fn slot_for(self: *const Inbox, records: *const Records, address: Io.net.IpAddress) usize {
        var oldest: usize = 0;
        for (records[0..self.length], 0..) |record, index| {
            if (record.address.eql(&address)) return index;
            if (record.revision < records[oldest].revision) oldest = index;
        }
        if (self.length < peers_max) return self.length;
        return oldest;
    }

    pub fn copy_since(
        self: *Inbox,
        io: Io,
        revision: *u64,
        output: []Io.net.IpAddress,
    ) ![]Io.net.IpAddress {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        if (revision.* > self.revision) return error.InvalidDiscoveryState;
        var count: usize = 0;
        for (self.stored()) |record| {
            if (record.revision > revision.*) count += 1;
        }
        if (count > output.len) return error.BufferTooSmall;
        var index: usize = 0;
        for (self.stored()) |record| {
            if (record.revision <= revision.*) continue;
            output[index] = record.address;
            index += 1;
        }
        revision.* = self.revision;
        return output[0..count];
    }

    pub fn next_since(self: *Inbox, io: Io, revision: *u64) !?Io.net.IpAddress {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        if (revision.* > self.revision) return error.InvalidDiscoveryState;
        var next: ?Record = null;
        for (self.stored()) |record| {
            if (record.revision <= revision.*) continue;
            if (next == null or record.revision < next.?.revision) next = record;
        }
        const record = next orelse return null;
        revision.* = record.revision;
        return record.address;
    }

    pub fn current_revision(self: *Inbox, io: Io) !u64 {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        return self.revision;
    }

    pub fn acknowledge(self: *Inbox, io: Io, revision: u64) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.wake_queued = false;
        if (self.revision > revision) self.notify(io);
    }

    pub fn attach(self: *Inbox, io: Io, signal: Signal) !void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.signal) |previous| {
            if (previous.context != signal.context or previous.notify != signal.notify)
                return error.EngineBusy;
            return;
        }
        self.signal = signal;
        self.wake_queued = false;
        if (self.length != 0) self.notify(io);
    }

    pub fn detach(self: *Inbox, io: Io, context: *anyopaque) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.signal) |signal| if (signal.context == context) {
            self.signal = null;
            self.wake_queued = false;
        };
    }

    fn notify(self: *Inbox, io: Io) void {
        if (self.wake_queued) return;
        if (self.signal) |signal| {
            self.wake_queued = true;
            signal.notify(signal.context, io);
        }
    }
};

const SignalCounter = struct {
    value: usize = 0,

    fn notify(context: *anyopaque, _: Io) void {
        const self: *SignalCounter = @ptrCast(@alignCast(context));
        self.value += 1;
    }
};

test "peer inbox: pending updates coalesce and new consumers replay retained contacts" {
    const io = testing_io;
    var inbox_records: Records = undefined;
    var inbox: Inbox = .{ .records = &inbox_records };
    var counter: SignalCounter = .{};
    var other: SignalCounter = .{};
    const signal: Signal = .{ .context = &counter, .notify = SignalCounter.notify };
    try inbox.push(io, .{ .ip4 = .loopback(5001) });
    try inbox.attach(io, signal);
    try inbox.attach(io, signal);
    try std.testing.expectError(error.EngineBusy, inbox.attach(io, .{
        .context = &other,
        .notify = SignalCounter.notify,
    }));
    try inbox.push(io, .{ .ip4 = .loopback(5002) });
    try inbox.push(io, .{ .ip4 = .loopback(5001) });
    try std.testing.expectEqual(@as(usize, 1), counter.value);
    var output: [peers_max]Io.net.IpAddress = undefined;
    var revision: u64 = 0;
    try std.testing.expectEqual(@as(usize, 2), (try inbox.copy_since(io, &revision, &output)).len);
    try std.testing.expectEqual(@as(usize, 0), (try inbox.copy_since(io, &revision, &output)).len);
    inbox.acknowledge(io, revision);
    try inbox.push(io, .{ .ip4 = .loopback(5001) });
    const changed = try inbox.copy_since(io, &revision, &output);
    try std.testing.expectEqual(@as(usize, 1), changed.len);
    try std.testing.expectEqual(@as(u16, 5001), changed[0].getPort());
    try std.testing.expectEqual(@as(usize, 2), counter.value);
    inbox.detach(io, &other);
    inbox.detach(io, &counter);
    try inbox.push(io, .{ .ip4 = .loopback(5003) });
    try std.testing.expectEqual(@as(usize, 2), counter.value);
    revision = 0;
    try std.testing.expectEqual(@as(usize, 3), (try inbox.copy_since(io, &revision, &output)).len);
}

test "peer inbox: exhaustion invalid cursors and undersized copies leave state unchanged" {
    const io = testing_io;
    var inbox_records: Records = undefined;
    var inbox: Inbox = .{ .records = &inbox_records };
    try std.testing.expectError(error.InvalidPort, inbox.push(io, .{ .ip4 = .loopback(0) }));
    for (0..peers_max) |index| try inbox.push(io, .{ .ip4 = .loopback(@intCast(index + 1)) });
    try inbox.push(io, .{ .ip4 = .loopback(1) });
    try inbox.push(io, .{ .ip4 = .loopback(6000) });
    const before = inbox.revision;
    try std.testing.expectEqual(@as(usize, peers_max), inbox.length);
    try std.testing.expectEqual(@as(u16, 6000), inbox_records[1].address.getPort());
    try std.testing.expectEqual(@as(u16, 1), inbox_records[0].address.getPort());
    var revision: u64 = 0;
    var output: [peers_max]Io.net.IpAddress = undefined;
    try std.testing.expectError(error.BufferTooSmall, inbox.copy_since(io, &revision, output[0..1]));
    try std.testing.expectEqual(@as(u64, 0), revision);
    revision = before + 1;
    try std.testing.expectError(error.InvalidDiscoveryState, inbox.copy_since(io, &revision, &output));
    inbox.revision = std.math.maxInt(u64);
    try std.testing.expectError(error.GenerationExhausted, inbox.push(io, .{ .ip4 = .loopback(1) }));
    try std.testing.expectEqual(@as(usize, peers_max), inbox.length);
}

const SignalProbe = struct {
    calls: std.atomic.Value(u32) = .init(0),
    entered: Io.Event = .unset,
    release: Io.Event = .unset,
    blocked: bool = false,

    fn notify(context: *anyopaque, io: Io) void {
        const self: *SignalProbe = @ptrCast(@alignCast(context));
        _ = self.calls.fetchAdd(1, .acq_rel);
        self.entered.set(io);
        if (self.blocked) self.release.waitUncancelable(io);
    }
};

const DetachProbe = struct {
    inbox: *Inbox,
    context: *anyopaque,
    done: std.atomic.Value(bool) = .init(false),

    fn run(self: *DetachProbe, io: Io) void {
        self.inbox.detach(io, self.context);
        self.done.store(true, .release);
    }
};

fn push_one(inbox: *Inbox, io: Io) !void {
    try inbox.push(io, .{ .ip4 = .loopback(1234) });
}

test "peer inbox: detach waits for borrowed signal completion" {
    const io = testing_io;
    var inbox_records: Records = undefined;
    var inbox: Inbox = .{ .records = &inbox_records };
    var probe: SignalProbe = .{ .blocked = true };
    const signal: Signal = .{ .context = &probe, .notify = SignalProbe.notify };
    try inbox.attach(io, signal);
    var future = try io.concurrent(push_one, .{ &inbox, io });
    defer {
        probe.release.set(io);
        _ = future.cancel(io) catch {};
    }
    try probe.entered.wait(io);
    var detacher: DetachProbe = .{ .inbox = &inbox, .context = &probe };
    var detached = try io.concurrent(DetachProbe.run, .{ &detacher, io });
    defer {
        probe.release.set(io);
        detached.cancel(io);
    }
    try io.sleep(.fromMilliseconds(5), .awake);
    try std.testing.expect(!detacher.done.load(.acquire));
    probe.release.set(io);
    try future.await(io);
    detached.await(io);
    try std.testing.expect(detacher.done.load(.acquire));
    probe.blocked = false;
    try inbox.attach(io, signal);
    try inbox.attach(io, signal);
    try std.testing.expectEqual(@as(u32, 2), probe.calls.load(.acquire));
    inbox.detach(io, &probe);
    try inbox.push(io, .{ .ip4 = .loopback(1235) });
    try std.testing.expectEqual(@as(u32, 2), probe.calls.load(.acquire));
}

test "peer inbox: unseen updates renew one consumed notice without duplicate wakes" {
    const io = testing_io;
    var inbox_records: Records = undefined;
    var inbox: Inbox = .{ .records = &inbox_records };
    var counter: SignalCounter = .{};
    try inbox.attach(io, .{ .context = &counter, .notify = SignalCounter.notify });
    try inbox.push(io, .{ .ip4 = .loopback(1234) });
    var revision: u64 = 0;
    var addresses: [peers_max]Io.net.IpAddress = undefined;
    _ = try inbox.copy_since(io, &revision, &addresses);
    for (0..128) |_| try inbox.push(io, .{ .ip4 = .loopback(1235) });
    try std.testing.expectEqual(@as(usize, 1), counter.value);
    inbox.acknowledge(io, revision);
    try std.testing.expectEqual(@as(usize, 2), counter.value);
    const pending = try inbox.copy_since(io, &revision, &addresses);
    try std.testing.expectEqual(@as(usize, 1), pending.len);
    try std.testing.expectEqual(@as(u16, 1235), pending[0].getPort());
    inbox.acknowledge(io, revision);
    try std.testing.expectEqual(@as(usize, 2), counter.value);
    try inbox.push(io, .{ .ip4 = .loopback(1236) });
    try std.testing.expectEqual(@as(usize, 3), counter.value);
}

test "peer inbox: individual delivery retains revisions and coalesced replacements" {
    const io = testing_io;
    var inbox_records: Records = undefined;
    var inbox: Inbox = .{ .records = &inbox_records };
    var counter: SignalCounter = .{};
    try inbox.attach(io, .{ .context = &counter, .notify = SignalCounter.notify });
    const first: Io.net.IpAddress = .{ .ip4 = .loopback(5001) };
    const second: Io.net.IpAddress = .{ .ip4 = .loopback(5002) };
    try inbox.push(io, first);
    try inbox.push(io, second);
    try inbox.push(io, first);
    try std.testing.expectEqual(@as(usize, 1), counter.value);
    var revision: u64 = 0;
    try std.testing.expect((try inbox.next_since(io, &revision)).?.eql(&second));
    try std.testing.expectEqual(@as(u64, 2), revision);
    try std.testing.expect((try inbox.next_since(io, &revision)).?.eql(&first));
    try std.testing.expectEqual(@as(u64, 3), revision);
    try std.testing.expect((try inbox.next_since(io, &revision)) == null);
    inbox.acknowledge(io, try inbox.current_revision(io));
    try inbox.push(io, second);
    try std.testing.expectEqual(@as(usize, 2), counter.value);
    try std.testing.expect((try inbox.next_since(io, &revision)).?.eql(&second));
    try std.testing.expectEqual(@as(u64, 4), revision);
    revision = 5;
    try std.testing.expectError(error.InvalidDiscoveryState, inbox.next_since(io, &revision));
    try std.testing.expectEqual(@as(u64, 5), revision);
}
