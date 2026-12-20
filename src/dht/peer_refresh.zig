const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const lookup = @import("lookup.zig");
const monitor_module = @import("monitor.zig");
const inbox_module = @import("../session/peer_inbox.zig");
const deadline = @import("../session/transfer_deadline.zig");

pub const interval_ms_min = 1000;
const policy_poll_ms = 25;

pub const Task = struct {
    bootstrap: Io.net.IpAddress,
    workspace: *lookup.Workspace,
    mutex: *Io.Mutex,
    monitor: *monitor_module.Monitor,
    inbox: *inbox_module.Inbox,
    info_hash: [20]u8,
    node_id: ?[20]u8,
    deadline_ms: i64,
    policy_deadline_ms: ?*std.atomic.Value(i64) = null,
    timeout_ms: u32,

    pub fn start(self: Task, io: Io) !Io.Future(void) {
        if (self.timeout_ms == 0 or self.timeout_ms > 60000) return error.InvalidTimeout;
        if (self.bootstrap.getPort() == 0) return error.InvalidPort;
        if (self.monitor.peer_refresh_active.swap(true, .acq_rel))
            return error.InvalidDiscoveryState;
        self.monitor.peer_phase.store(.waiting, .release);
        errdefer self.monitor.stop_peer_refresh();
        return io.concurrent(run, .{ self, io });
    }

    fn run(self: Task, io: Io) void {
        defer self.monitor.stop_peer_refresh();
        self.run_inner(io) catch |err| {
            if (err != error.Canceled) self.monitor.failed(err) catch {};
        };
    }

    fn run_inner(self: Task, io: Io) !void {
        var next_ms: i64 = 0;
        while (true) {
            const current_ms = Io.Clock.awake.now(io).toMilliseconds();
            const finish_ms = self.execution_deadline_ms();
            if (current_ms >= finish_ms) {
                if (self.policy_deadline_ms == null) return;
                try io.sleep(.fromMilliseconds(policy_poll_ms), .awake);
                continue;
            }
            const wake_ms = if (self.policy_deadline_ms != null)
                @min(finish_ms, current_ms +| policy_poll_ms)
            else
                finish_ms;
            if (!try self.monitor.wait_peer_refresh(io, wake_ms)) continue;
            if (!try self.wait_for_turn(io, next_ms)) {
                self.monitor.peer_refresh_requested.store(true, .release);
                continue;
            }
            self.refresh(io, &next_ms) catch |err| {
                if (err == error.Canceled) return err;
                try self.monitor.failed(err);
            };
        }
    }

    fn wait_for_turn(self: Task, io: Io, next_ms: i64) !bool {
        while (true) {
            const current_ms = Io.Clock.awake.now(io).toMilliseconds();
            const finish_ms = self.execution_deadline_ms();
            if (current_ms >= finish_ms) return false;
            if (current_ms >= next_ms) return true;
            const remaining_ms = @min(finish_ms, next_ms) - current_ms;
            const wait_ms = if (self.policy_deadline_ms != null)
                @min(remaining_ms, policy_poll_ms)
            else
                remaining_ms;
            try io.sleep(.fromMilliseconds(@intCast(wait_ms)), .awake);
        }
    }

    fn refresh(self: Task, io: Io, next_ms: *i64) !void {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        next_ms.* = try deadline.finish_ms(.{
            .now_ms = Io.Clock.awake.now(io).toMilliseconds(),
            .timeout_ms = interval_ms_min,
        });
        self.monitor.peer_refresh_requested.store(false, .release);
        try self.monitor.begin_peer_lookup(true);
        defer self.monitor.end_peer_lookup(true);
        var identity: [20]u8 = undefined;
        if (self.node_id) |node_id| {
            identity = node_id;
        } else io.random(&identity);
        const finish_ms = try deadline.operation_finish_ms(.{
            .now_ms = Io.Clock.awake.now(io).toMilliseconds(),
            .finish_ms = self.execution_deadline_ms(),
            .timeout_ms = self.timeout_ms,
        });
        const peers = try lookup.get_peers(io, .{
            .bootstrap = self.bootstrap,
            .info_hash = self.info_hash,
            .node_id = identity,
            .deadline_ms = finish_ms,
            .timeout_ms = self.timeout_ms,
        }, self.workspace);
        for (peers) |peer| try self.inbox.push(io, peer);
    }

    fn execution_deadline_ms(self: Task) i64 {
        if (self.policy_deadline_ms) |value| {
            const current_ms = value.load(.acquire);
            if (current_ms != 0) return current_ms;
        }
        return self.deadline_ms;
    }
};

const TestResponder = struct {
    socket: Io.net.Socket,
    received_ms: [2]i64 = undefined,
    rounds_max: usize = 2,

    fn serve(self: *TestResponder, io: Io) !void {
        const message = @import("message.zig");
        const bencode = @import("../bencode.zig");
        for (self.received_ms[0..self.rounds_max]) |*received_ms| {
            var packet: [1024]u8 = undefined;
            const request = try self.socket.receiveTimeout(io, &packet, .{
                .duration = .{ .raw = .fromSeconds(3), .clock = .awake },
            });
            received_ms.* = Io.Clock.awake.now(io).toMilliseconds();
            var nodes: [64]bencode.Node = undefined;
            const parsed = try message.envelope(request.data, &nodes);
            const readonly_index = parsed.tree.get(parsed.tree.root_index, "ro") orelse
                return error.MissingReadonly;
            const readonly = parsed.tree.get_node(readonly_index) orelse
                return error.MissingReadonly;
            try std.testing.expectEqual(@as(i64, 1), readonly.data.integer);
            var response: [256]u8 = undefined;
            var writer: Io.Writer = .fixed(&response);
            try writer.writeAll("d1:rd2:id20:abcdefghijklmnopqrst");
            try writer.writeAll("5:token0:6:valuesl6:\x7f\x00\x00\x01\x04\xd2ee1:t4:");
            try writer.writeAll(parsed.transaction);
            try writer.writeAll("1:y1:re");
            try self.socket.send(io, &request.from, writer.buffered());
        }
    }
};

fn wait_for_peer(io: Io, inbox: *inbox_module.Inbox, revision: *u64) !void {
    const finish_ms = Io.Clock.awake.now(io).toMilliseconds() + 2500;
    var peers: [inbox_module.peers_max]Io.net.IpAddress = undefined;
    while (Io.Clock.awake.now(io).toMilliseconds() < finish_ms) {
        const changed = try inbox.copy_since(io, revision, &peers);
        if (changed.len != 0) {
            try std.testing.expectEqual(@as(usize, 1), changed.len);
            try std.testing.expectEqual(@as(u16, 1234), changed[0].getPort());
            return;
        }
        try io.sleep(.fromMilliseconds(5), .awake);
    }
    return error.Timeout;
}

test "DHT peer refresh: manual readonly rounds coalesce and forward repeated contacts" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(lookup.Workspace);
    defer std.testing.allocator.destroy(workspace);
    var responder: TestResponder = .{
        .socket = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).bind(io, .{
            .mode = .dgram,
            .protocol = .udp,
        }),
    };
    defer responder.socket.close(io);
    var server = try io.concurrent(TestResponder.serve, .{ &responder, io });
    defer _ = server.cancel(io) catch {};
    var monitor: monitor_module.Monitor = .{};
    var inbox_records: inbox_module.Records = undefined;
    var inbox: inbox_module.Inbox = .{ .records = &inbox_records };
    var mutex: Io.Mutex = .init;
    const task: Task = .{
        .bootstrap = responder.socket.address,
        .workspace = workspace,
        .mutex = &mutex,
        .monitor = &monitor,
        .inbox = &inbox,
        .info_hash = @splat(2),
        .node_id = @splat(3),
        .deadline_ms = Io.Clock.awake.now(io).toMilliseconds() + 5000,
        .timeout_ms = 500,
    };
    var future = try task.start(io);
    defer future.cancel(io);
    try std.testing.expectError(error.InvalidDiscoveryState, task.start(io));
    try io.sleep(.fromMilliseconds(25), .awake);
    try std.testing.expectEqual(@as(u32, 0), monitor.snapshot().lookups);
    try mutex.lock(io);
    for (0..3) |_| try std.testing.expect(monitor.request_reannounce(io));
    try io.sleep(.fromMilliseconds(1100), .awake);
    mutex.unlock(io);
    var revision: u64 = 0;
    try wait_for_peer(io, &inbox, &revision);
    try std.testing.expect(monitor.request_reannounce(io));
    try wait_for_peer(io, &inbox, &revision);
    try server.await(io);
    future.cancel(io);
    try std.testing.expect(responder.received_ms[1] - responder.received_ms[0] >= 990);
    try std.testing.expectEqual(@as(u32, 2), monitor.snapshot().lookups);
    try std.testing.expectEqual(@as(u32, 0), monitor.snapshot().announces);
    try std.testing.expectEqual(@as(u32, 0), monitor.snapshot().failures);
    try std.testing.expectEqual(monitor_module.Phase.stopped, monitor.snapshot().phase);
    try std.testing.expect(!monitor.request_reannounce(io));
}

test "DHT peer refresh: cancel while workspace is borrowed joins before teardown" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(lookup.Workspace);
    defer std.testing.allocator.destroy(workspace);
    var monitor: monitor_module.Monitor = .{};
    var inbox_records: inbox_module.Records = undefined;
    var inbox: inbox_module.Inbox = .{ .records = &inbox_records };
    var mutex: Io.Mutex = .init;
    try mutex.lock(io);
    defer mutex.unlock(io);
    var future = try (Task{
        .bootstrap = .{ .ip4 = .loopback(1234) },
        .workspace = workspace,
        .mutex = &mutex,
        .monitor = &monitor,
        .inbox = &inbox,
        .info_hash = @splat(2),
        .node_id = null,
        .deadline_ms = Io.Clock.awake.now(io).toMilliseconds() + 1000,
        .timeout_ms = 500,
    }).start(io);
    defer future.cancel(io);
    try std.testing.expect(monitor.request_reannounce(io));
    try io.sleep(.fromMilliseconds(5), .awake);
    future.cancel(io);
    try std.testing.expectEqual(@as(u32, 0), monitor.snapshot().lookups);
    try std.testing.expect(!monitor.peer_refresh_active.load(.acquire));
    try std.testing.expect(!monitor.request_reannounce(io));
}

test "DHT peer refresh: invalid startup and absolute expiry issue no queries" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(lookup.Workspace);
    defer std.testing.allocator.destroy(workspace);
    var monitor: monitor_module.Monitor = .{};
    var inbox_records: inbox_module.Records = undefined;
    var inbox: inbox_module.Inbox = .{ .records = &inbox_records };
    var mutex: Io.Mutex = .init;
    var task: Task = .{
        .bootstrap = .{ .ip4 = .loopback(1234) },
        .workspace = workspace,
        .mutex = &mutex,
        .monitor = &monitor,
        .inbox = &inbox,
        .info_hash = @splat(2),
        .node_id = null,
        .deadline_ms = Io.Clock.awake.now(io).toMilliseconds() + 5,
        .timeout_ms = 0,
    };
    try std.testing.expectError(error.InvalidTimeout, task.start(io));
    task.timeout_ms = 60001;
    try std.testing.expectError(error.InvalidTimeout, task.start(io));
    task.timeout_ms = 500;
    task.bootstrap = .{ .ip4 = .loopback(0) };
    try std.testing.expectError(error.InvalidPort, task.start(io));
    try std.testing.expect(!monitor.peer_refresh_active.load(.acquire));
    task.bootstrap = .{ .ip4 = .loopback(1234) };
    var future = try task.start(io);
    defer future.cancel(io);
    future.await(io);
    try std.testing.expectEqual(monitor_module.Phase.stopped, monitor.snapshot().phase);
    try std.testing.expectEqual(@as(u32, 0), monitor.snapshot().lookups);
    try std.testing.expectEqual(@as(u64, 0), inbox.revision);
    try std.testing.expect(!monitor.request_reannounce(io));
}

test "DHT peer refresh: idle policy preserves queued discovery for a new epoch" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(lookup.Workspace);
    defer std.testing.allocator.destroy(workspace);
    var responder: TestResponder = .{
        .socket = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).bind(io, .{
            .mode = .dgram,
            .protocol = .udp,
        }),
        .rounds_max = 1,
    };
    defer responder.socket.close(io);
    var server = try io.concurrent(TestResponder.serve, .{ &responder, io });
    defer _ = server.cancel(io) catch {};
    var monitor: monitor_module.Monitor = .{};
    var inbox_records: inbox_module.Records = undefined;
    var inbox: inbox_module.Inbox = .{ .records = &inbox_records };
    var mutex: Io.Mutex = .init;
    var policy: std.atomic.Value(i64) = .init(0);
    var future = try (Task{
        .bootstrap = responder.socket.address,
        .workspace = workspace,
        .mutex = &mutex,
        .monitor = &monitor,
        .inbox = &inbox,
        .info_hash = @splat(2),
        .node_id = null,
        .deadline_ms = Io.Clock.awake.now(io).toMilliseconds() + 5,
        .policy_deadline_ms = &policy,
        .timeout_ms = 500,
    }).start(io);
    defer future.cancel(io);
    try io.sleep(.fromMilliseconds(30), .awake);
    try std.testing.expect(monitor.request_reannounce(io));
    try io.sleep(.fromMilliseconds(5), .awake);
    try std.testing.expectEqual(@as(u32, 0), monitor.snapshot().lookups);
    policy.store(Io.Clock.awake.now(io).toMilliseconds() + 2000, .release);
    var revision: u64 = 0;
    try wait_for_peer(io, &inbox, &revision);
    try server.await(io);
    try std.testing.expectEqual(@as(u32, 1), monitor.snapshot().lookups);
    try std.testing.expectEqual(@as(u32, 0), monitor.snapshot().failures);
    future.cancel(io);
    try std.testing.expect(!monitor.request_reannounce(io));
}
