const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const lookup_module = @import("lookup.zig");
const message = @import("message.zig");
const monitor_module = @import("monitor.zig");
const announcements = @import("announcements.zig");
const RefusingSend = @import("resend.zig").RefusingSend;
const schedule_module = @import("../tracker/schedule.zig");
const udp_send = @import("../net/udp_send.zig");

pub const Workspace = struct {
    lookup: lookup_module.Workspace = .{},
    tokens: [lookup_module.nodes_max]lookup_module.Token = @splat(.{}),
    jobs: announcements.Jobs = .{},
};

pub const Task = struct {
    io: Io,
    workspace: *Workspace,
    monitor: *monitor_module.Monitor,
    peer_inbox: ?*@import("../session/peer_inbox.zig").Inbox = null,
    info_hash: [20]u8,
    node_id: [20]u8,
    bootstrap: Io.net.IpAddress,
    address: Io.net.IpAddress,
    timeout_ms: u32 = 3000,
    interval_seconds: u32 = 900,

    pub fn start(self: Task) !Io.Future(void) {
        try self.validate();
        self.monitor.phase.store(.looking_up, .release);
        return self.io.concurrent(run, .{self}) catch |err| {
            self.record_terminal_failure(err);
            self.monitor.phase.store(.stopped, .release);
            return err;
        };
    }

    fn validate(self: Task) !void {
        if (self.timeout_ms == 0 or self.timeout_ms > 60000 or self.interval_seconds == 0) {
            return error.InvalidTimeout;
        }
        try message.validate_address(self.bootstrap);
        if (self.address.getPort() == 0) return error.InvalidPort;
        if (std.meta.activeTag(self.bootstrap) != std.meta.activeTag(self.address)) {
            return error.AddressFamilyUnsupported;
        }
    }

    fn run(self: Task) void {
        defer self.monitor.phase.store(.stopped, .release);
        self.loop() catch |err| {
            if (err != error.Canceled) self.record_terminal_failure(err);
        };
    }

    fn record_terminal_failure(self: Task, err: anyerror) void {
        self.monitor.failed(err) catch |failure| {
            self.monitor.failure.store(@intFromError(failure), .release);
        };
    }

    fn loop(self: Task) !void {
        const local: Io.net.IpAddress = switch (self.bootstrap) {
            .ip4 => .{ .ip4 = .{ .bytes = @splat(0), .port = 0 } },
            .ip6 => .{ .ip6 = .{ .bytes = @splat(0), .port = 0 } },
        };
        const socket = try local.bind(self.io, .{ .mode = .dgram, .protocol = .udp });
        defer socket.close(self.io);
        var schedule: schedule_module.Schedule = .{};
        while (true) {
            try self.io.checkCancel();
            const successful = self.round(socket) catch |err| {
                if (err == error.Canceled or err == error.CounterExhausted) return err;
                try self.monitor.failed(err);
                try schedule.failed(now_ms(self.io));
                try self.wait(&schedule);
                continue;
            };
            if (successful) {
                try schedule.succeeded(now_ms(self.io), self.interval_seconds);
            } else try schedule.failed(now_ms(self.io));
            try self.wait(&schedule);
        }
    }

    fn wait(self: Task, schedule: *schedule_module.Schedule) !void {
        self.monitor.phase.store(.waiting, .release);
        while (true) {
            try self.io.checkCancel();
            if (self.monitor.take_reannounce()) schedule.request(now_ms(self.io));
            if (now_ms(self.io) >= schedule.next_ms) return;
            try self.monitor.wait_until(self.io, schedule.next_ms);
        }
    }

    fn round(self: Task, socket: Io.net.Socket) !bool {
        const started_ms = now_ms(self.io);
        const finish_ms = started_ms + self.timeout_ms;
        const lookup_finish_ms = started_ms + @max(self.timeout_ms / 2, 1);
        self.workspace.tokens = @splat(.{});
        try self.monitor.begin_lookup();
        const peers = lookup_module.get_peers_with_socket(self.io, .{
            .bootstrap = self.bootstrap,
            .info_hash = self.info_hash,
            .node_id = self.node_id,
            .deadline_ms = lookup_finish_ms,
            .timeout_ms = self.timeout_ms,
            .tokens = &self.workspace.tokens,
        }, socket, &self.workspace.lookup) catch |err| {
            if (err != error.NoPeers and err != error.Timeout) return err;
            return self.announce_after_lookup(socket, finish_ms, err);
        };
        try self.forward_peers(peers);
        return self.announce_after_lookup(socket, finish_ms, error.NoPeers);
    }

    fn forward_peers(self: Task, peers: []const Io.net.IpAddress) !void {
        const inbox = self.peer_inbox orelse return;
        for (peers) |peer| {
            if (!peer.eql(&self.address)) try inbox.push(self.io, peer);
        }
    }

    fn announce_after_lookup(
        self: Task,
        socket: Io.net.Socket,
        finish_ms: i64,
        lookup_failure: anyerror,
    ) !bool {
        self.workspace.jobs = announcements.Jobs.init(
            &self.workspace.lookup.candidates,
            &self.workspace.tokens,
            self.info_hash,
        );
        if (self.workspace.jobs.len == 0) return lookup_failure;
        self.monitor.phase.store(.announcing, .release);
        var exchange = Exchange{ .task = self, .socket = socket, .finish_ms = finish_ms };
        const successful = try exchange.run();
        if (!successful and !exchange.failure_recorded) try exchange.record_failure(error.Timeout);
        return successful;
    }
};

const Exchange = struct {
    task: Task,
    socket: Io.net.Socket,
    finish_ms: i64,
    packets: u32 = 0,
    acknowledged: u8 = 0,
    query_timeout_ms: u32 = 0,
    failure_recorded: bool = false,

    fn run(self: *Exchange) !bool {
        const jobs = &self.task.workspace.jobs;
        const waves = (jobs.len + lookup_module.queries_in_flight_max - 1) /
            lookup_module.queries_in_flight_max;
        const remaining_ms = @max(self.finish_ms - now_ms(self.task.io), 1);
        self.query_timeout_ms = @intCast(@max(@divTrunc(remaining_ms, @max(waves, 1)), 1));
        while (now_ms(self.task.io) < self.finish_ms) {
            try self.task.io.checkCancel();
            try self.expire();
            if (self.acknowledged == 0) try self.send_again();
            const query_finish_ms = @min(
                now_ms(self.task.io) + self.query_timeout_ms,
                self.finish_ms,
            );
            while (jobs.take(query_finish_ms)) |index| try self.send(index);
            if (jobs.active == 0) return self.acknowledged != 0;
            if (self.packets == lookup_module.packets_max) return error.TooManyPackets;
            var wake_ms = jobs.next_deadline(self.finish_ms);
            if (self.acknowledged == 0) wake_ms = jobs.next_resend(wake_ms);
            const response = self.socket.receiveTimeout(
                self.task.io,
                &self.task.workspace.lookup.packet,
                deadline(wake_ms),
            ) catch |err| {
                if (err == error.Canceled) return err;
                if (!peer_failure(err)) return err;
                if (err == error.Timeout) continue;
                self.packets += 1;
                continue;
            };
            self.packets += 1;
            if (!response.flags.trunc) try self.receive(response.from, response.data);
        }
        for (jobs.entries[0..jobs.len], 0..) |job, index| {
            if (job.state != .active) continue;
            jobs.finish(@intCast(index), false);
            try self.record_failure(error.Timeout);
        }
        return self.acknowledged != 0;
    }

    fn record_failure(self: *Exchange, err: anyerror) !void {
        try self.task.monitor.failed(err);
        self.failure_recorded = true;
    }

    fn expire(self: *Exchange) !void {
        const count = self.task.workspace.jobs.expire(now_ms(self.task.io));
        for (0..count) |_| try self.record_failure(error.Timeout);
    }

    fn send_again(self: *Exchange) !void {
        const jobs = &self.task.workspace.jobs;
        for (jobs.entries[0..jobs.len], 0..) |*job, index| {
            if (job.state != .active or !job.resend.due(now_ms(self.task.io))) continue;
            self.transmit(@intCast(index)) catch |err| if (!peer_failure(err)) return err;
        }
    }

    fn send(self: *Exchange, index: u8) !void {
        const workspace = self.task.workspace;
        const job = &workspace.jobs.entries[index];
        const started_ms = now_ms(self.task.io);
        if (started_ms >= job.deadline_ms) {
            workspace.jobs.finish(index, false);
            try self.record_failure(error.Timeout);
            return;
        }
        job.resend = .start(started_ms);
        self.transmit(index) catch |err| {
            if (!peer_failure(err)) return err;
            workspace.jobs.finish(index, false);
            try self.record_failure(err);
        };
    }

    fn transmit(self: *Exchange, index: u8) !void {
        const workspace = self.task.workspace;
        const job = workspace.jobs.entries[index];
        const record = workspace.lookup.candidates.records[job.record];
        const token = &workspace.tokens[job.record];
        var output: [512]u8 = undefined;
        const request = try message.encode_announce(.{
            .id = self.task.node_id,
            .info_hash = self.task.info_hash,
            .port = self.task.address.getPort(),
            .token = token.bytes[0..token.len],
            .transaction = job.transaction,
        }, &output);
        return udp_send.send(self.task.io, &self.socket, &record.address, request, deadline(
            job.deadline_ms,
        ));
    }

    fn receive(self: *Exchange, address: Io.net.IpAddress, source: []const u8) !void {
        const workspace = self.task.workspace;
        var expected_source = false;
        for (workspace.jobs.entries[0..workspace.jobs.len]) |job| {
            const record = workspace.lookup.candidates.records[job.record];
            if (job.state == .active and record.address.eql(&address)) expected_source = true;
        }
        if (!expected_source) return;
        const parsed = message.envelope(source, &workspace.lookup.parser_nodes) catch return;
        const index = workspace.jobs.matches(parsed.transaction) orelse return;
        const job = workspace.jobs.entries[index];
        const record = workspace.lookup.candidates.records[job.record];
        if (!record.address.eql(&address)) return;
        if (now_ms(self.task.io) >= job.deadline_ms) return;
        const response = message.decode_announce(parsed) catch |err| {
            if (err == error.UnexpectedDhtMessage) return;
            workspace.jobs.finish(index, false);
            try self.record_failure(err);
            return;
        };
        if (response == .failure or !std.mem.eql(u8, &response.success, &record.id.?)) {
            workspace.jobs.finish(index, false);
            try self.record_failure(error.DhtAnnounceRejected);
            return;
        }
        workspace.jobs.finish(index, true);
        self.acknowledged += 1;
        try self.task.monitor.announced();
    }
};

fn now_ms(io: Io) i64 {
    return Io.Clock.awake.now(io).toMilliseconds();
}

fn deadline(finish_ms: i64) Io.Timeout {
    return .{ .deadline = .{
        .clock = .awake,
        .raw = .fromNanoseconds(@as(i96, finish_ms) * std.time.ns_per_ms),
    } };
}

fn peer_failure(err: anyerror) bool {
    return switch (err) {
        error.Timeout,
        error.ConnectionRefused,
        error.PortUnreachable,
        error.ConnectionAborted,
        error.ConnectionResetByPeer,
        error.SocketUnconnected,
        error.HostUnreachable,
        error.NetworkUnreachable,
        error.NetworkDown,
        => true,
        else => false,
    };
}

const Remote = struct {
    socket: Io.net.Socket,
    rounds: u8,
    source: ?Io.net.IpAddress = null,
    identity: ?[20]u8 = null,
    lookup_transaction: [4]u8 = undefined,
    lost_packets: u8 = 0,

    fn serve(self: *Remote, io: Io) !void {
        var bytes: [512]u8 = undefined;
        var parser_nodes: [128]@import("../bencode.zig").Node = undefined;
        for (0..self.rounds) |round_index| {
            try self.lose_packets(io, &bytes);
            const request = try self.socket.receiveTimeout(io, &bytes, deadline(now_ms(io) + 5000));
            try self.observe(request.from);
            const parsed = try message.envelope(request.data, &parser_nodes);
            try self.verify_id(parsed);
            self.lookup_transaction = parsed.transaction[0..4].*;
            try self.lookup_reply(io, request.from, parsed.transaction, round_index);
            try self.lose_packets(io, &bytes);
            const announce = try self.socket.receiveTimeout(
                io,
                &bytes,
                deadline(now_ms(io) + 2000),
            );
            try self.observe(announce.from);
            const query = try message.envelope(announce.data, &parser_nodes);
            try self.verify_id(query);
            try std.testing.expectEqual(@as(usize, 4), query.transaction.len);
            try std.testing.expect(query.transaction[0] == self.lookup_transaction[0] ^ 0x80);
            try std.testing.expectEqualSlices(
                u8,
                self.lookup_transaction[1..],
                query.transaction[1..],
            );
            const arguments = query.tree.get(query.tree.root_index, "a").?;
            const token = query.tree.get_node(query.tree.get(arguments, "token").?).?;
            try std.testing.expectEqualStrings(
                if (round_index == 0) "first-token" else "second-token",
                query.tree.bytes(token.data.string).?,
            );
            const port = query.tree.get_node(query.tree.get(arguments, "port").?).?;
            try std.testing.expectEqual(@as(i64, 6881), port.data.integer);
            try self.ack(io, announce.from, query.transaction);
        }
    }

    fn lose_packets(self: *Remote, io: Io, bytes: []u8) !void {
        for (0..self.lost_packets) |_|
            _ = try self.socket.receiveTimeout(io, bytes, deadline(now_ms(io) + 2000));
    }

    fn verify_id(self: *Remote, parsed: message.Envelope) !void {
        const arguments = parsed.tree.get(parsed.tree.root_index, "a") orelse
            return error.MissingArguments;
        const index = parsed.tree.get(arguments, "id") orelse return error.MissingIdentity;
        const node = parsed.tree.get_node(index) orelse return error.MissingIdentity;
        if (node.data != .string) return error.InvalidIdentity;
        const bytes = parsed.tree.bytes(node.data.string) orelse return error.InvalidIdentity;
        try std.testing.expectEqual(@as(usize, 20), bytes.len);
        if (self.identity) |previous| try std.testing.expectEqualSlices(u8, &previous, bytes);
        self.identity = bytes[0..20].*;
    }

    fn observe(self: *Remote, address: Io.net.IpAddress) !void {
        if (self.source) |previous| try std.testing.expect(previous.eql(&address));
        self.source = address;
    }

    fn lookup_reply(
        self: *Remote,
        io: Io,
        address: Io.net.IpAddress,
        transaction: []const u8,
        round_index: usize,
    ) !void {
        var output: [256]u8 = undefined;
        var writer: Io.Writer = .fixed(&output);
        const token = if (round_index == 0) "first-token" else "second-token";
        try writer.print("d1:rd2:id20:abcdefghijklmnopqrst5:nodes0:5:token{d}:", .{token.len});
        try writer.writeAll(token);
        try writer.writeAll("e1:t4:");
        try writer.writeAll(transaction);
        try writer.writeAll("1:y1:re");
        try self.socket.sendTimeout(io, &address, writer.buffered(), deadline(now_ms(io) + 1000));
    }

    fn ack(self: *Remote, io: Io, address: Io.net.IpAddress, transaction: []const u8) !void {
        var output: [128]u8 = undefined;
        var writer: Io.Writer = .fixed(&output);
        try writer.writeAll("d1:rd2:id20:abcdefghijklmnopqrste1:t4:");
        try writer.writeAll(transaction);
        try writer.writeAll("1:y1:re");
        try self.socket.sendTimeout(io, &address, writer.buffered(), deadline(now_ms(io) + 1000));
    }
};

test "DHT announcer: periodic token refresh keeps socket identity and exact TCP port" {
    const io = testing_io;
    var remote = Remote{
        .socket = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).bind(io, .{
            .mode = .dgram,
            .protocol = .udp,
        }),
        .rounds = 2,
    };
    defer remote.socket.close(io);
    var server = try io.concurrent(Remote.serve, .{ &remote, io });
    defer _ = server.cancel(io) catch {};
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    in_place.assign_defaults(@TypeOf(workspace.*), workspace);
    var monitor: monitor_module.Monitor = .{};
    var future = try (Task{
        .io = io,
        .workspace = workspace,
        .monitor = &monitor,
        .info_hash = @splat(2),
        .node_id = @splat(3),
        .bootstrap = remote.socket.address,
        .address = .{ .ip4 = .loopback(6881) },
        .timeout_ms = 1000,
        .interval_seconds = 1,
    }).start();
    defer future.cancel(io);
    try server.await(io);
    for (0..1000) |_| {
        if (monitor.announces.load(.acquire) == 2) break;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    try std.testing.expectEqual(@as(u32, 2), monitor.snapshot().announces);
    future.cancel(io);
    const snapshot = monitor.snapshot();
    try std.testing.expectEqual(@as(u32, 2), snapshot.lookups);
    try std.testing.expectEqual(@as(u32, 2), snapshot.announces);
    try std.testing.expectEqual(@as(u32, 0), snapshot.failures);
    try std.testing.expectEqual(monitor_module.Phase.stopped, snapshot.phase);
    var bytes: [512]u8 = undefined;
    try std.testing.expectError(error.Timeout, remote.socket.receiveTimeout(
        io,
        &bytes,
        deadline(now_ms(io) + 25),
    ));
}

test "DHT announcer: one lost query and one lost announce do not fail the first round" {
    const io = testing_io;
    var remote = Remote{
        .socket = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).bind(io, .{
            .mode = .dgram,
            .protocol = .udp,
        }),
        .rounds = 1,
        .lost_packets = 1,
    };
    defer remote.socket.close(io);
    var server = try io.concurrent(Remote.serve, .{ &remote, io });
    defer _ = server.cancel(io) catch {};
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    in_place.assign_defaults(@TypeOf(workspace.*), workspace);
    var monitor: monitor_module.Monitor = .{};
    var future = try (Task{
        .io = io,
        .workspace = workspace,
        .monitor = &monitor,
        .info_hash = @splat(2),
        .node_id = @splat(3),
        .bootstrap = remote.socket.address,
        .address = .{ .ip4 = .loopback(6881) },
        .timeout_ms = 10000,
    }).start();
    defer future.cancel(io);
    try server.await(io);
    for (0..1000) |_| {
        if (monitor.announces.load(.acquire) == 1) break;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    const snapshot = monitor.snapshot();
    try std.testing.expectEqual(@as(u32, 1), snapshot.lookups);
    try std.testing.expectEqual(@as(u32, 1), snapshot.announces);
    try std.testing.expectEqual(@as(u32, 0), snapshot.failures);
}

test "DHT announcer: source transaction identity and deadline gate every ACK" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    in_place.assign_defaults(@TypeOf(workspace.*), workspace);
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(1234) };
    try workspace.lookup.candidates.add(address, "abcdefghijklmnopqrst".*);
    workspace.lookup.candidates.records[0].status = .done;
    workspace.lookup.candidates.records[0].transaction = .{ 0xf4, 'e', 's', 't' };
    workspace.tokens[0].valid = true;
    workspace.jobs = announcements.Jobs.init(
        &workspace.lookup.candidates,
        &workspace.tokens,
        @splat(0),
    );
    _ = workspace.jobs.take(now_ms(io) + 1000);
    var monitor: monitor_module.Monitor = .{};
    var exchange = Exchange{
        .task = .{
            .io = io,
            .workspace = workspace,
            .monitor = &monitor,
            .info_hash = @splat(0),
            .node_id = @splat(1),
            .bootstrap = address,
            .address = .{ .ip4 = .loopback(6881) },
        },
        .socket = undefined,
        .finish_ms = now_ms(io) + 1000,
    };
    const good = "d1:rd2:id20:abcdefghijklmnopqrste1:t4:test1:y1:re";
    try exchange.receive(.{ .ip4 = .loopback(9999) }, good);
    try exchange.receive(address, "d1:rd2:id20:abcdefghijklmnopqrste1:t4:nope1:y1:re");
    try exchange.receive(address, "d1:ad2:id20:abcdefghijklmnopqrste1:q4:ping1:t4:test1:y1:qe");
    try std.testing.expectEqual(@as(u8, 1), workspace.jobs.active);
    try std.testing.expectEqual(@as(u32, 0), monitor.snapshot().announces);
    try exchange.receive(address, "d1:rd2:id20:ABCDEFGHIJKLMNOPQRSTe1:t4:test1:y1:re");
    try std.testing.expectEqualStrings("DhtAnnounceRejected", monitor.snapshot().error_name);
    try std.testing.expectEqual(@as(u8, 0), workspace.jobs.active);
    workspace.jobs.entries[0].state = .queued;
    _ = workspace.jobs.take(now_ms(io) + 1000);
    try exchange.receive(address, good);
    try std.testing.expectEqual(@as(u32, 1), monitor.snapshot().announces);
    workspace.jobs.entries[0].state = .queued;
    _ = workspace.jobs.take(0);
    try exchange.receive(address, good);
    try std.testing.expectEqual(@as(u32, 1), monitor.snapshot().announces);
    try exchange.expire();
    try std.testing.expectEqual(@as(u8, 0), workspace.jobs.active);
}

test "DHT announcer: an announce refused for lack of system buffers waits for its deadline" {
    const testing = @import("../io/testing.zig");
    var refusal: testing.SendRefusal = undefined;
    const io = refusal.install(testing_io, .{ .period = 1 });
    defer refusal.uninstall();
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const socket = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer socket.close(io);
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    in_place.assign_defaults(@TypeOf(workspace.*), workspace);
    try workspace.lookup.candidates.add(socket.address, "abcdefghijklmnopqrst".*);
    workspace.lookup.candidates.records[0].status = .done;
    workspace.lookup.candidates.records[0].transaction = "test".*;
    workspace.tokens[0].valid = true;
    workspace.jobs = announcements.Jobs.init(
        &workspace.lookup.candidates,
        &workspace.tokens,
        @splat(0),
    );
    var monitor: monitor_module.Monitor = .{};
    var exchange = Exchange{
        .task = .{
            .io = io,
            .workspace = workspace,
            .monitor = &monitor,
            .info_hash = @splat(0),
            .node_id = @splat(1),
            .bootstrap = socket.address,
            .address = .{ .ip4 = .loopback(6881) },
        },
        .socket = socket,
        .finish_ms = now_ms(io) + 1000,
    };
    try exchange.send(workspace.jobs.take(now_ms(io) + 1000).?);
    try std.testing.expectEqual(@as(u32, 1), refusal.refused_count());
    try std.testing.expectEqual(@as(u8, 1), workspace.jobs.active);
    try std.testing.expectEqual(@as(u32, 0), monitor.snapshot().failures);
}

test "DHT announcer: cancellation interrupts lookup and closes its UDP socket" {
    const io = testing_io;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const remote = try address.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer remote.close(io);
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    in_place.assign_defaults(@TypeOf(workspace.*), workspace);
    var monitor: monitor_module.Monitor = .{};
    var future = try (Task{
        .io = io,
        .workspace = workspace,
        .monitor = &monitor,
        .info_hash = @splat(2),
        .node_id = @splat(3),
        .bootstrap = remote.address,
        .address = .{ .ip4 = .loopback(6881) },
        .timeout_ms = 10000,
    }).start();
    defer future.cancel(io);
    var bytes: [256]u8 = undefined;
    const request = try remote.receiveTimeout(io, &bytes, deadline(now_ms(io) + 2000));
    const started_ms = now_ms(io);
    future.cancel(io);
    try std.testing.expect(now_ms(io) - started_ms < 1000);
    try std.testing.expectEqual(monitor_module.Phase.stopped, monitor.snapshot().phase);
    try std.testing.expectEqual(@as(u32, 1), monitor.snapshot().lookups);
    try std.testing.expectEqual(@as(u32, 0), monitor.snapshot().failures);
    const rebound = try request.from.bind(io, .{ .mode = .dgram, .protocol = .udp });
    rebound.close(io);
    try std.testing.expectError(error.Timeout, remote.receiveTimeout(
        io,
        &bytes,
        deadline(now_ms(io) + 25),
    ));
}

test "DHT announcer: each announce keeps its own repeat schedule and survives a refused repeat" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    in_place.assign_defaults(@TypeOf(workspace.*), workspace);
    for (0..2) |index| {
        var id: [20]u8 = @splat(0);
        id[19] = @intCast(index + 1);
        try workspace.lookup.candidates.add(.{ .ip4 = .loopback(@intCast(1000 + index)) }, id);
        workspace.lookup.candidates.records[index].status = .done;
        workspace.lookup.candidates.records[index].transaction = .{ 0, 0, 0, @intCast(index) };
        workspace.tokens[index].valid = true;
    }
    const candidates = &workspace.lookup.candidates;
    workspace.jobs = announcements.Jobs.init(candidates, &workspace.tokens, @splat(0));
    const jobs = &workspace.jobs;
    var refusing: RefusingSend = .{ .now_ms = 1000 };
    var monitor: monitor_module.Monitor = .{};
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(6881) };
    var exchange = Exchange{
        .task = .{
            .io = refusing.io(),
            .workspace = workspace,
            .monitor = &monitor,
            .info_hash = @splat(0),
            .node_id = @splat(1),
            .bootstrap = address,
            .address = address,
        },
        .socket = .{ .handle = undefined, .address = address },
        .finish_ms = 9000,
    };
    const first = jobs.take(9000).?;
    jobs.entries[first].resend = .start(1000);
    refusing.now_ms = 1750;
    try exchange.send_again();
    const second = jobs.take(9000).?;
    jobs.entries[second].resend = .start(1750);
    try std.testing.expectEqual(@as(i64, 2000), jobs.next_resend(9000));
    refusing.now_ms = 2000;
    try exchange.send_again();
    try std.testing.expectEqual(@as(i64, 2250), jobs.entries[first].resend.next_ms);
    try std.testing.expectEqual(@as(i64, 2500), jobs.entries[second].resend.next_ms);
    try std.testing.expectEqual(@as(u8, 2), jobs.active);
    try std.testing.expectEqual(@as(u32, 0), monitor.snapshot().failures);
    try exchange.send(first);
    try std.testing.expectEqual(@as(u8, 1), jobs.active);
    try std.testing.expectEqual(@as(u32, 1), monitor.snapshot().failures);
}

const InterleavedLookupClock = struct {
    monitor: *monitor_module.Monitor,
    fired: bool = false,
    unexpected: bool = false,

    fn now(context: ?*anyopaque, _: Io.Clock) Io.Timestamp {
        const self: *InterleavedLookupClock = @ptrCast(@alignCast(context.?));
        if (!self.fired) {
            self.fired = true;
            if (self.monitor.begin_peer_lookup(false)) |_| {
                defer self.monitor.end_peer_lookup(false);
                self.monitor.failed(error.NoPeers) catch {
                    self.unexpected = true;
                };
            } else |_| self.unexpected = true;
        }
        return .fromNanoseconds(2000000);
    }
};

test "DHT announcer: peer lookup failure never hides an expired publisher round" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    in_place.assign_defaults(@TypeOf(workspace.*), workspace);
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(1234) };
    try workspace.lookup.candidates.add(address, @splat(3));
    workspace.lookup.candidates.records[0].status = .done;
    workspace.lookup.candidates.records[0].transaction = .{ 1, 2, 3, 4 };
    workspace.tokens[0].valid = true;
    var monitor: monitor_module.Monitor = .{};
    var clock: InterleavedLookupClock = .{ .monitor = &monitor };
    var vtable = Io.failing.vtable.*;
    vtable.now = InterleavedLookupClock.now;
    const io: Io = .{ .userdata = &clock, .vtable = &vtable };
    const task = Task{
        .io = io,
        .workspace = workspace,
        .monitor = &monitor,
        .info_hash = @splat(2),
        .node_id = @splat(3),
        .bootstrap = address,
        .address = address,
    };
    try std.testing.expect(!try task.announce_after_lookup(undefined, 1, error.NoPeers));
    try std.testing.expect(clock.fired);
    try std.testing.expect(!clock.unexpected);
    try std.testing.expectEqual(@as(u32, 2), monitor.snapshot().failures);
    try std.testing.expectEqualStrings("Timeout", monitor.snapshot().error_name);
}

test "DHT announcer: terminal monitor saturation is observable without wrapping" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    in_place.assign_defaults(@TypeOf(workspace.*), workspace);
    var monitor: monitor_module.Monitor = .{};
    monitor.failures.store(std.math.maxInt(u32), .release);
    const task = Task{
        .io = Io.failing,
        .workspace = workspace,
        .monitor = &monitor,
        .info_hash = @splat(2),
        .node_id = @splat(3),
        .bootstrap = .{ .ip4 = .loopback(1234) },
        .address = .{ .ip4 = .loopback(6881) },
    };
    try std.testing.expectError(error.ConcurrencyUnavailable, task.start());
    const snapshot = monitor.snapshot();
    try std.testing.expectEqual(std.math.maxInt(u32), snapshot.failures);
    try std.testing.expectEqualStrings("CounterExhausted", snapshot.error_name);
    try std.testing.expectEqual(monitor_module.Phase.stopped, snapshot.phase);
}

test "DHT announcer: forwarding retains peers once and excludes its own listener" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var monitor: monitor_module.Monitor = .{};
    var inbox_records: @import("../session/peer_inbox.zig").Records = undefined;
    var inbox: @import("../session/peer_inbox.zig").Inbox = .{ .records = &inbox_records };
    const own: Io.net.IpAddress = .{ .ip4 = .loopback(6881) };
    const peer: Io.net.IpAddress = .{ .ip4 = .loopback(6882) };
    const task: Task = .{
        .io = io,
        .workspace = workspace,
        .monitor = &monitor,
        .peer_inbox = &inbox,
        .info_hash = @splat(1),
        .node_id = @splat(2),
        .bootstrap = own,
        .address = own,
    };
    try task.forward_peers(&.{ own, peer, peer });
    var addresses: [2]Io.net.IpAddress = undefined;
    var revision: u64 = 0;
    const peers = try inbox.copy_since(io, &revision, &addresses);
    try std.testing.expectEqual(@as(usize, 1), peers.len);
    try std.testing.expect(peers[0].eql(&peer));
    try std.testing.expectEqual(@as(u64, 2), revision);
}
