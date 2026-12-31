const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const handshake = @import("../peer/handshake.zig");
const routes = @import("incoming_routes.zig");
const Signal = @import("peer_inbox.zig").Signal;
const duplex = @import("../net/mse/duplex.zig");

pub const pending_max = 2;
pub const burst_max = 32;
pub const Inbound = struct {
    queue: *Queue,
    ticket: routes.Ticket,
    listen_port: u16 = 0,
};
pub const Accepted = struct {
    stream: Io.net.Stream,
    prefix: [handshake.prefix_bytes_len]u8,
    filter_lease: ?@import("../net/ip_filter_controller.zig").TcpLease = null,
    encryption: ?*duplex.Slot = null,
    remote_override: ?@import("relay_origins.zig").Origin = null,

    pub fn channel_encryption(self: *const Accepted) ?*duplex.Duplex {
        const slot = self.encryption orelse return null;
        return &slot.duplex;
    }

    pub fn close(self: Accepted, io: Io) void {
        if (self.encryption) |slot| slot.release();
        if (self.filter_lease) |lease| lease.release();
        self.stream.close(io);
    }
};

pub const Queue = struct {
    mutex: Io.Mutex = .init,
    ticket: ?routes.Ticket = null,
    generation: u64 = 0,
    pending_inline: [pending_max]Accepted = undefined,
    pending_attached: []Accepted = &.{},
    room: usize = 0,
    head: usize = 0,
    length: usize = 0,
    signal: ?Signal = null,
    wake_queued: bool = false,

    fn pending(self: *Queue) []Accepted {
        if (self.pending_attached.len != 0) return self.pending_attached;
        return &self.pending_inline;
    }

    fn pop(self: *Queue) Accepted {
        const slots = self.pending();
        const result = slots[self.head];
        self.length -= 1;
        self.head = if (self.length == 0) 0 else (self.head + 1) % slots.len;
        return result;
    }

    pub fn expect_burst(self: *Queue, io: Io, ticket: routes.Ticket, room: usize) !void {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        if (self.matches(ticket)) self.room = room;
    }

    pub fn activate(self: *Queue, io: Io, ticket: routes.Ticket) !void {
        if (ticket.index >= routes.routes_capacity_max or ticket.handle == 0 or ticket.generation == 0)
            return error.InvalidIncomingRoute;
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        if (self.matches(ticket)) return;
        if (self.ticket != null or self.signal != null) return error.EngineBusy;
        if (ticket.generation <= self.generation) return error.InvalidIncomingRoute;
        self.generation = ticket.generation;
        self.ticket = ticket;
    }

    pub fn offer(self: *Queue, io: Io, ticket: routes.Ticket, accepted: Accepted) !void {
        if (accepted.filter_lease) |lease| try lease.check();
        _ = try handshake.decode_prefix(&accepted.prefix);
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        if (!self.matches(ticket)) return error.InvalidIncomingRoute;
        const slots = self.pending();
        const capacity = @min(slots.len, @max(pending_max, self.room));
        if (self.length >= capacity) return error.ConnectionCapacityExceeded;
        slots[(self.head + self.length) % slots.len] = accepted;
        self.length += 1;
        self.notify(io);
    }

    pub fn take(self: *Queue, io: Io, ticket: routes.Ticket) !?Accepted {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        if (!self.matches(ticket)) return error.InvalidIncomingRoute;
        while (self.length != 0) {
            const result = self.pop();
            if (result.filter_lease) |lease| lease.check() catch {
                result.close(io);
                continue;
            };
            return result;
        }
        return null;
    }

    pub fn pending_len(self: *Queue, io: Io, ticket: routes.Ticket) !usize {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        if (!self.matches(ticket)) return error.InvalidIncomingRoute;
        return self.length;
    }

    pub fn check(self: *Queue, io: Io, ticket: routes.Ticket) !void {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        if (!self.matches(ticket)) return error.InvalidIncomingRoute;
    }

    pub fn retire(self: *Queue, io: Io, ticket: routes.Ticket) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (!self.matches(ticket)) return;
        self.ticket = null;
        self.room = 0;
        while (self.length != 0) self.pop().close(io);
        self.notify(io);
    }

    pub fn attach(self: *Queue, io: Io, ticket: routes.Ticket, signal: Signal) !void {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        if (!self.matches(ticket)) return error.InvalidIncomingRoute;
        if (self.signal) |previous| {
            if (previous.context != signal.context or previous.notify != signal.notify)
                return error.EngineBusy;
            return;
        }
        self.signal = signal;
        self.wake_queued = false;
        if (self.length != 0) self.notify(io);
    }

    pub fn detach(self: *Queue, io: Io, context: *anyopaque) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.signal) |signal| if (signal.context == context) {
            self.signal = null;
            self.wake_queued = false;
        };
    }

    pub fn acknowledge(self: *Queue, io: Io) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.wake_queued = false;
    }

    fn matches(self: *const Queue, ticket: routes.Ticket) bool {
        const current = self.ticket orelse return false;
        return std.meta.eql(current, ticket);
    }

    fn notify(self: *Queue, io: Io) void {
        if (self.wake_queued) return;
        if (self.signal) |signal| {
            self.wake_queued = true;
            signal.notify(signal.context, io);
        }
    }
};

pub const TestPair = struct {
    client: Io.net.Stream,
    accepted: Accepted,

    pub fn init(io: Io) !TestPair {
        const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        var server = try address.listen(io, .{});
        defer server.deinit(io);
        const client = try @import("../net/tcp_deadline.zig").connect(
            io,
            server.socket.address,
            test_timeout,
        );
        errdefer client.close(io);
        const stream = try @import("../net/tcp_deadline.zig").accept(io, &server, test_timeout);
        errdefer stream.close(io);
        var bytes: [handshake.handshake_bytes_len]u8 = undefined;
        _ = try handshake.encode_handshake(.{
            .info_hash = @splat(1),
            .peer_id = @splat(2),
        }, &bytes);
        return .{ .client = client, .accepted = .{
            .stream = stream,
            .prefix = bytes[0..handshake.prefix_bytes_len].*,
        } };
    }
};

const test_timeout: Io.Timeout = .{
    .duration = .{ .clock = .awake, .raw = .fromMilliseconds(1000) },
};
pub const test_ticket: routes.Ticket = .{ .index = 0, .generation = 1, .handle = 1 };

pub fn expect_closed(io: Io, stream: Io.net.Stream) !void {
    var bytes: [1]u8 = undefined;
    var slices = [_][]u8{&bytes};
    const result = try io.operateTimeout(.{ .net_read = .{
        .socket_handle = stream.socket.handle,
        .data = &slices,
    } }, test_timeout);
    try std.testing.expectEqual(@as(usize, 0), (try result.net_read).data_len);
}

const TestSignal = struct {
    calls: usize = 0,

    fn notify(context: *anyopaque, _: Io) void {
        const self: *TestSignal = @ptrCast(@alignCast(context));
        self.calls += 1;
    }

    fn signal(self: *TestSignal) Signal {
        return .{ .context = self, .notify = notify };
    }
};

test "incoming TCP queue: bounded handoff transfers ownership and retirement drains pending" {
    const io = testing_io;
    var queue: Queue = .{};
    try queue.activate(io, test_ticket);
    defer queue.retire(io, test_ticket);
    var pairs: [pending_max + 1]TestPair = undefined;
    var caller_owned: [pending_max + 1]bool = @splat(false);
    var initialized: usize = 0;
    defer for (pairs[0..initialized], 0..) |pair, index| {
        if (caller_owned[index]) pair.accepted.close(io);
        pair.client.close(io);
    };
    for (&pairs, 0..) |*pair, index| {
        pair.* = try TestPair.init(io);
        initialized += 1;
        caller_owned[index] = true;
        if (index == pending_max) break;
        try queue.offer(io, test_ticket, pair.accepted);
        caller_owned[index] = false;
    }
    var counter: TestSignal = .{};
    try queue.attach(io, test_ticket, counter.signal());
    defer queue.detach(io, &counter);
    try std.testing.expectEqual(@as(usize, 1), counter.calls);
    try std.testing.expectError(error.ConnectionCapacityExceeded, queue.offer(
        io,
        test_ticket,
        pairs[pending_max].accepted,
    ));
    const first = (try queue.take(io, test_ticket)).?;
    defer first.close(io);
    try std.testing.expectEqual(pairs[0].accepted.stream.socket.handle, first.stream.socket.handle);
    try std.testing.expectEqualSlices(u8, &pairs[0].accepted.prefix, &first.prefix);
    queue.retire(io, test_ticket);
    try expect_closed(io, pairs[1].client);
    try std.testing.expectError(error.InvalidIncomingRoute, queue.take(io, test_ticket));
    var bytes: [1]u8 = undefined;
    var writer = first.stream.writer(io, &bytes);
    try writer.interface.writeAll("x");
    try writer.interface.flush();
    var reader = pairs[0].client.reader(io, &bytes);
    try std.testing.expectEqual(@as(u8, 'x'), try reader.interface.takeByte());
}

test "incoming TCP queue: a burst fits the announced room and wraps in order" {
    const io = testing_io;
    const room = 5;
    var storage: [burst_max]Accepted = undefined;
    var queue: Queue = .{ .pending_attached = &storage };
    try queue.activate(io, test_ticket);
    defer queue.retire(io, test_ticket);
    var pair = try TestPair.init(io);
    defer pair.client.close(io);
    defer pair.accepted.close(io);
    var marked = pair.accepted;
    for (0..pending_max) |_| try queue.offer(io, test_ticket, marked);
    try std.testing.expectError(
        error.ConnectionCapacityExceeded,
        queue.offer(io, test_ticket, marked),
    );
    try queue.expect_burst(io, test_ticket, room);
    var offered: u8 = pending_max;
    var taken: u8 = 0;
    for (0..pending_max) |_| _ = (try queue.take(io, test_ticket)).?;
    for (0..2 * burst_max) |_| {
        while (queue.length < room) : (offered += 1) {
            marked.prefix[handshake.prefix_bytes_len - 1] = offered;
            try queue.offer(io, test_ticket, marked);
        }
        try std.testing.expectError(
            error.ConnectionCapacityExceeded,
            queue.offer(io, test_ticket, marked),
        );
        const accepted = (try queue.take(io, test_ticket)).?;
        try std.testing.expectEqual(
            pending_max + taken,
            accepted.prefix[handshake.prefix_bytes_len - 1],
        );
        taken += 1;
    }
    while (try queue.take(io, test_ticket)) |_| {}
    try std.testing.expectEqual(@as(usize, 0), queue.head);
}

test "incoming TCP queue: stale generations cannot offer retire or attach a reused owner" {
    const io = testing_io;
    var queue: Queue = .{};
    try std.testing.expectError(error.InvalidIncomingRoute, queue.activate(io, .{
        .index = routes.routes_capacity_max,
        .generation = 1,
        .handle = 1,
    }));
    try queue.activate(io, test_ticket);
    var counter: TestSignal = .{};
    try queue.attach(io, test_ticket, counter.signal());
    try queue.attach(io, test_ticket, counter.signal());
    const next: routes.Ticket = .{ .index = 1, .generation = 2, .handle = 2 };
    queue.retire(io, test_ticket);
    try std.testing.expectError(error.EngineBusy, queue.activate(io, next));
    queue.detach(io, &counter);
    try std.testing.expectError(error.InvalidIncomingRoute, queue.activate(io, test_ticket));
    try queue.activate(io, next);
    defer queue.retire(io, next);
    const pair = try TestPair.init(io);
    defer pair.client.close(io);
    var caller_owned = true;
    defer if (caller_owned) pair.accepted.close(io);
    try std.testing.expectError(
        error.InvalidIncomingRoute,
        queue.offer(io, test_ticket, pair.accepted),
    );
    try std.testing.expectError(error.InvalidIncomingRoute, queue.attach(
        io,
        test_ticket,
        counter.signal(),
    ));
    queue.retire(io, test_ticket);
    try queue.check(io, next);
    var invalid = pair.accepted;
    invalid.prefix[0] = 0;
    try std.testing.expectError(error.InvalidProtocol, queue.offer(io, next, invalid));
    try queue.offer(io, next, pair.accepted);
    caller_owned = false;
    try queue.attach(io, next, counter.signal());
    defer queue.detach(io, &counter);
    try std.testing.expectEqual(@as(usize, 2), counter.calls);
    queue.acknowledge(io);
    queue.retire(io, next);
    try expect_closed(io, pair.client);
    try std.testing.expectEqual(@as(usize, 3), counter.calls);
}

const BorrowedSignal = struct {
    entered: Io.Event = .unset,
    release: Io.Event = .unset,
    detached: std.atomic.Value(bool) = .init(false),
    queue: *Queue,

    fn notify(context: *anyopaque, io: Io) void {
        const self: *BorrowedSignal = @ptrCast(@alignCast(context));
        self.entered.set(io);
        self.release.waitUncancelable(io);
    }

    fn retire(self: *BorrowedSignal, io: Io) void {
        self.queue.retire(io, test_ticket);
    }

    fn detach(self: *BorrowedSignal, io: Io) void {
        self.queue.detach(io, self);
        self.detached.store(true, .release);
    }
};

test "incoming TCP queue: detach joins a borrowed callback before owner reuse" {
    const io = testing_io;
    var queue: Queue = .{};
    try queue.activate(io, test_ticket);
    var signal: BorrowedSignal = .{ .queue = &queue };
    try queue.attach(io, test_ticket, .{ .context = &signal, .notify = BorrowedSignal.notify });
    defer queue.detach(io, &signal);
    var retired = try io.concurrent(BorrowedSignal.retire, .{ &signal, io });
    defer {
        signal.release.set(io);
        retired.cancel(io);
    }
    try signal.entered.wait(io);
    var detached = try io.concurrent(BorrowedSignal.detach, .{ &signal, io });
    defer {
        signal.release.set(io);
        detached.cancel(io);
    }
    try io.sleep(.fromMilliseconds(5), .awake);
    try std.testing.expect(!signal.detached.load(.acquire));
    signal.release.set(io);
    retired.await(io);
    detached.await(io);
    try std.testing.expect(signal.detached.load(.acquire));
    try queue.activate(io, .{ .index = 0, .generation = 2, .handle = 2 });
    queue.retire(io, .{ .index = 0, .generation = 2, .handle = 2 });
}

test "incoming TCP queue: ban removes queued ownership before delivery and releases its lease" {
    const io = testing_io;
    const controller = try std.testing.allocator.create(
        @import("../net/ip_filter_controller.zig").Controller,
    );
    defer std.testing.allocator.destroy(controller);
    in_place.assign_defaults(@TypeOf(controller.*), controller);
    var queue: Queue = .{};
    try queue.activate(io, test_ticket);
    defer queue.retire(io, test_ticket);
    var pair = try TestPair.init(io);
    defer pair.client.close(io);
    var transferred = false;
    defer if (!transferred) pair.accepted.close(io);
    pair.accepted.filter_lease = try controller.register_tcp(io, .{
        .stream = pair.accepted.stream,
        .peer_address = pair.accepted.stream.socket.address,
    });
    const copied_lease = pair.accepted.filter_lease.?;
    try queue.offer(io, test_ticket, pair.accepted);
    transferred = true;
    _ = try controller.ban_peer(io, pair.accepted.stream.socket.address);
    try std.testing.expect((try queue.take(io, test_ticket)) == null);
    try std.testing.expectEqual(@as(u32, 0), controller.snapshot(io).tcp_connections);
    try std.testing.expectError(error.InvalidIpFilterLease, copied_lease.check());
    try expect_closed(io, pair.client);
}
