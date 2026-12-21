const std = @import("std");
const in_place = @import("io/in_place.zig");
const testing_io = @import("io/testing.zig").io();
const bencode = @import("bencode.zig");
const holepunch = @import("peer/holepunch/root.zig");
const utp_mux = @import("net/utp/multiplexer.zig");
const utp_stream = @import("net/utp/stream.zig");
const wire = holepunch.message;
const transport = holepunch.transport;
const Driver = holepunch.Driver;
const Action = holepunch.driver.Action;
const Endpoint = wire.Endpoint;
const Io = std.Io;
const testing = std.testing;

test {
    _ = holepunch;
}

const relay_local_id: u8 = 4;
const initiator_local_id: u8 = 9;
const target_local_id: u8 = 7;
const relay_at_initiator: u64 = 10;
const relay_at_target: u64 = 20;
const initiator_at_relay: u64 = 1;
const target_at_relay: u64 = 2;
const initiator_payload = "initiator to target over shared bind";
const target_payload = "target to initiator over crossed SYN";

fn handshake_id(comptime local_id: u8) !?u8 {
    var nodes: [16]bencode.Node = undefined;
    const source = std.fmt.comptimePrint("d1:md12:ut_holepunchi{d}eee", .{local_id});
    return wire.parse_handshake_id(source, &nodes);
}

const Peers = struct {
    relay: *Driver,
    initiator: *Driver,
    target: *Driver,
    relay_endpoint: Endpoint,

    fn init(drivers: *[3]Driver, initiator_ep: Endpoint, target_ep: Endpoint) !Peers {
        const relay_endpoint = try Endpoint.parseLiteral("127.0.0.1:6883");
        const own = [_]Endpoint{};
        for (drivers) |*entry| entry.init(.{ .self_endpoints = &own });
        const peers: Peers = .{
            .relay = &drivers[0],
            .initiator = &drivers[1],
            .target = &drivers[2],
            .relay_endpoint = relay_endpoint,
        };
        try peers.relay.on_peer_connected(initiator_at_relay, initiator_ep);
        const initiator_id = try handshake_id(initiator_local_id);
        try peers.relay.on_extension_handshake(initiator_at_relay, initiator_id);
        try peers.relay.on_peer_connected(target_at_relay, target_ep);
        try peers.relay.on_extension_handshake(target_at_relay, try handshake_id(target_local_id));
        try peers.initiator.on_peer_connected(relay_at_initiator, relay_endpoint);
        const relay_id = try handshake_id(relay_local_id);
        try peers.initiator.on_extension_handshake(relay_at_initiator, relay_id);
        try peers.target.on_peer_connected(relay_at_target, relay_endpoint);
        try peers.target.on_extension_handshake(relay_at_target, try handshake_id(relay_local_id));
        return peers;
    }
};

fn deliver(action: Action, receiver: *Driver, sender_id: u64, local_id: u8, now_ms: u64) !void {
    var frame: [wire.frame_bytes_max]u8 = undefined;
    const bytes = try action.encode_frame(&frame);
    _ = try wire.decode_frame(bytes, local_id);
    try receiver.on_extension_message(sender_id, bytes[6..], now_ms);
}

fn route_relay_output(peers: Peers, now_ms: u64) !void {
    var sink: [4]Action = undefined;
    const actions = peers.relay.poll(&sink);
    try testing.expectEqual(@as(usize, 2), actions.len);
    for (actions) |action| {
        switch (action.send.peer_id) {
            initiator_at_relay => try deliver(
                action,
                peers.initiator,
                relay_at_initiator,
                initiator_local_id,
                now_ms,
            ),
            target_at_relay => try deliver(
                action,
                peers.target,
                relay_at_target,
                target_local_id,
                now_ms,
            ),
            else => return error.UnexpectedRecipient,
        }
    }
}

fn single_dial(driver: *Driver) !Action.Dial {
    var sink: [2]Action = undefined;
    const actions = driver.poll(&sink);
    if (actions.len != 1 or actions[0] != .dial) return error.ExpectedDial;
    return actions[0].dial;
}

const Echo = struct {
    mux: *utp_mux.Multiplexer,
    workspace: *utp_stream.Workspace,
    finish_us: u64,
    expected: []const u8,

    fn run(self: Echo, io: Io) !void {
        const handle = try self.mux.accept(io, self.finish_us);
        var stream = try utp_stream.Stream.from_multiplexer(io, handle, .{
            .timeout_ms = 8000,
            .finish_us = self.finish_us,
        }, self.workspace);
        defer stream.deinit();
        var received: [64]u8 = undefined;
        const view = received[0..self.expected.len];
        try stream.read_all_until(view, self.finish_us);
        try testing.expectEqualStrings(self.expected, view);
        try stream.write_all_until(view, self.finish_us);
        var receipt: [1]u8 = undefined;
        try stream.read_all_until(&receipt, self.finish_us);
        try testing.expectEqual(@as(u8, 1), receipt[0]);
    }
};

const Dialer = struct {
    mux: *utp_mux.Multiplexer,
    workspace: *utp_stream.Workspace,
    dial: Action.Dial,
    payload: []const u8,

    fn run(self: Dialer, io: Io) !void {
        const plan = try transport.plan(self.dial, try transport.awake_now_us(io));
        const bound = try self.mux.address(io);
        var stream = try transport.dial(io, self.mux, plan, self.workspace);
        defer stream.deinit();
        try testing.expect(stream.socket.address.eql(&bound));
        try testing.expect(stream.address.eql(&self.dial.endpoint));
        try stream.write_all_until(self.payload, plan.finish_us);
        var echoed: [64]u8 = undefined;
        const view = echoed[0..self.payload.len];
        try stream.read_all_until(view, plan.finish_us);
        try testing.expectEqualStrings(self.payload, view);
        try stream.write_all_until(&.{1}, plan.finish_us);
    }
};

const Nat = struct {
    initiator: *utp_mux.Multiplexer,
    target: *utp_mux.Multiplexer,
    workspaces: *[5]utp_stream.Workspace,
    drivers: *[3]Driver,

    fn init(io: Io) !Nat {
        const initiator = try testing.allocator.create(utp_mux.Multiplexer);
        errdefer testing.allocator.destroy(initiator);
        const target = try testing.allocator.create(utp_mux.Multiplexer);
        errdefer testing.allocator.destroy(target);
        const workspaces = try testing.allocator.create([5]utp_stream.Workspace);
        errdefer testing.allocator.destroy(workspaces);
        const drivers = try testing.allocator.create([3]Driver);
        errdefer testing.allocator.destroy(drivers);
        in_place.assign_defaults(@TypeOf(initiator.*), initiator);
        in_place.assign_defaults(@TypeOf(target.*), target);
        const finish_us = try transport.awake_now_us(io) + 30000000;
        const loopback: Endpoint = .{ .ip4 = .loopback(0) };
        try initiator.start(io, .{ .address = loopback, .finish_us = finish_us });
        errdefer initiator.stop(io) catch {};
        try target.start(io, .{
            .address = loopback,
            .finish_us = finish_us,
            .inbound_filter = .solicited_only,
        });
        return .{
            .initiator = initiator,
            .target = target,
            .workspaces = workspaces,
            .drivers = drivers,
        };
    }

    fn deinit(self: Nat, io: Io) void {
        self.initiator.stop(io) catch {};
        self.target.stop(io) catch {};
        testing.allocator.destroy(self.drivers);
        testing.allocator.destroy(self.workspaces);
        testing.allocator.destroy(self.target);
        testing.allocator.destroy(self.initiator);
    }
};

fn direct_dial_blocked(io: Io, nat: Nat, target_ep: Endpoint) !void {
    const now_ms = try transport.awake_now_ms(io);
    const plan = try transport.plan(.{
        .endpoint = target_ep,
        .relay_id = 0,
        .deadline_ms = now_ms + 400,
        .role = .initiator,
    }, try transport.awake_now_us(io));
    if (transport.dial(io, nat.initiator, plan, &nat.workspaces[4])) |stream| {
        var direct = stream;
        direct.deinit();
        return error.FilterAdmittedUnsolicitedSyn;
    } else |_| {}
    try testing.expect(nat.target.snapshot(io).filtered >= 1);
    try testing.expectEqual(@as(u16, 0), nat.initiator.snapshot(io).active);
}

fn await_filtered(io: Io, mux: *utp_mux.Multiplexer, baseline: u64) !void {
    for (0..400) |_| {
        if (mux.snapshot(io).filtered > baseline) return;
        try io.sleep(.fromMilliseconds(5), .awake);
    }
    return error.InitiatorSynNotObserved;
}

fn signal_rendezvous(io: Io, peers: Peers, target_ep: Endpoint) !void {
    const now_ms = try transport.awake_now_ms(io);
    try peers.initiator.on_pex_peer(
        relay_at_initiator,
        target_ep,
        wire.pex_flag_utp | wire.pex_flag_holepunch,
    );
    const outcome = try peers.initiator.on_connect_failed(target_ep, now_ms);
    try testing.expectEqual(holepunch.driver.Outcome.rendezvous_queued, outcome);
    var sink: [2]Action = undefined;
    const request = peers.initiator.poll(&sink);
    try testing.expectEqual(@as(usize, 1), request.len);
    try deliver(request[0], peers.relay, initiator_at_relay, relay_local_id, now_ms);
    try route_relay_output(peers, now_ms);
}

test "three party BEP55 rendezvous opens filtered uTP path with crossed SYN on shared binds" {
    const io = testing_io;
    const nat = try Nat.init(io);
    defer nat.deinit(io);
    const initiator_ep = try nat.initiator.address(io);
    const target_ep = try nat.target.address(io);
    try direct_dial_blocked(io, nat, target_ep);
    const peers = try Peers.init(nat.drivers, initiator_ep, target_ep);
    try signal_rendezvous(io, peers, target_ep);
    const initiator_dial = try single_dial(peers.initiator);
    const target_dial = try single_dial(peers.target);
    try testing.expectEqual(holepunch.driver.Role.initiator, initiator_dial.role);
    try testing.expectEqual(holepunch.driver.Role.target, target_dial.role);
    try testing.expect(initiator_dial.endpoint.eql(&target_ep));
    try testing.expect(target_dial.endpoint.eql(&initiator_ep));
    const finish_us = initiator_dial.deadline_ms * 1000;
    var initiator_echo = try io.concurrent(Echo.run, .{ Echo{
        .mux = nat.initiator,
        .workspace = &nat.workspaces[0],
        .finish_us = finish_us,
        .expected = target_payload,
    }, io });
    defer _ = initiator_echo.cancel(io) catch {};
    var target_echo = try io.concurrent(Echo.run, .{ Echo{
        .mux = nat.target,
        .workspace = &nat.workspaces[1],
        .finish_us = finish_us,
        .expected = initiator_payload,
    }, io });
    defer _ = target_echo.cancel(io) catch {};
    const baseline = nat.target.snapshot(io).filtered;
    var initiator_side = try io.concurrent(Dialer.run, .{ Dialer{
        .mux = nat.initiator,
        .workspace = &nat.workspaces[2],
        .dial = initiator_dial,
        .payload = initiator_payload,
    }, io });
    defer _ = initiator_side.cancel(io) catch {};
    try await_filtered(io, nat.target, baseline);
    try (Dialer{
        .mux = nat.target,
        .workspace = &nat.workspaces[3],
        .dial = target_dial,
        .payload = target_payload,
    }).run(io);
    try initiator_side.await(io);
    try initiator_echo.await(io);
    try target_echo.await(io);
    peers.initiator.on_dial_finished(target_ep);
    peers.target.on_dial_finished(initiator_ep);
    try testing.expect(nat.target.snapshot(io).filtered > baseline);
    try testing.expectEqual(@as(u64, 0), nat.initiator.snapshot(io).filtered);
}

test "relay refusal reaches initiator as correlated failure without dial" {
    var drivers: [3]Driver = undefined;
    const initiator_ep = try Endpoint.parseLiteral("127.0.0.1:7001");
    const target_ep = try Endpoint.parseLiteral("127.0.0.1:7002");
    const peers = try Peers.init(&drivers, initiator_ep, target_ep);
    try peers.relay.on_extension_handshake(target_at_relay, 0);
    try peers.initiator.on_pex_peer(relay_at_initiator, target_ep, wire.pex_flag_holepunch);
    _ = try peers.initiator.on_connect_failed(target_ep, 50);
    var sink: [2]Action = undefined;
    const request = peers.initiator.poll(&sink);
    try deliver(request[0], peers.relay, initiator_at_relay, relay_local_id, 51);
    const refusal = peers.relay.poll(&sink);
    try testing.expectEqual(@as(usize, 1), refusal.len);
    try deliver(refusal[0], peers.initiator, relay_at_initiator, initiator_local_id, 52);
    const result = peers.initiator.poll(&sink);
    try testing.expectEqual(@as(usize, 1), result.len);
    try testing.expectEqual(wire.ErrorCode.no_support, result[0].failed.code.?);
    try testing.expectEqual(@as(usize, 0), peers.target.pending_actions());
}

const libtorrent_initiator_connect = [_]u8{ 1, 0, 127, 0, 0, 1, 0xb8, 0x13 };
const libtorrent_target_connect = [_]u8{ 1, 0, 127, 0, 0, 1, 0xb8, 0x14 };
const libtorrent_not_connected = [_]u8{ 2, 0, 127, 0, 0, 1, 0, 1, 0, 0, 0, 2 };
const libtorrent_no_self = [_]u8{ 2, 0, 127, 0, 0, 1, 0xb8, 0x14, 0, 0, 0, 4 };

test "libtorrent 2.1.2 captured relay replies drive initiator and target roles" {
    var drivers: [3]Driver = undefined;
    const initiator_ep = try Endpoint.parseLiteral("127.0.0.1:47124");
    const target_ep = try Endpoint.parseLiteral("127.0.0.1:47123");
    const absent_ep = try Endpoint.parseLiteral("127.0.0.1:1");
    const peers = try Peers.init(&drivers, initiator_ep, target_ep);
    const flags = wire.pex_flag_utp | wire.pex_flag_holepunch;
    var sink: [4]Action = undefined;
    for ([_]Endpoint{ target_ep, absent_ep, initiator_ep }) |endpoint| {
        try peers.initiator.on_pex_peer(relay_at_initiator, endpoint, flags);
        _ = try peers.initiator.on_connect_failed(endpoint, 10);
    }
    try testing.expectEqual(@as(usize, 3), peers.initiator.poll(&sink).len);
    try peers.initiator.on_extension_message(relay_at_initiator, &libtorrent_initiator_connect, 11);
    try testing.expect((try single_dial(peers.initiator)).endpoint.eql(&target_ep));
    try peers.target.on_extension_message(relay_at_target, &libtorrent_target_connect, 11);
    const target_dial = try single_dial(peers.target);
    try testing.expect(target_dial.endpoint.eql(&initiator_ep));
    try testing.expectEqual(holepunch.driver.Role.target, target_dial.role);
    try peers.initiator.on_extension_message(relay_at_initiator, &libtorrent_not_connected, 12);
    try peers.initiator.on_extension_message(relay_at_initiator, &libtorrent_no_self, 12);
    const failures = peers.initiator.poll(&sink);
    try testing.expectEqual(@as(usize, 2), failures.len);
    try testing.expectEqual(wire.ErrorCode.not_connected, failures[0].failed.code.?);
    try testing.expect(failures[0].failed.endpoint.eql(&absent_ep));
    try testing.expectEqual(wire.ErrorCode.no_self, failures[1].failed.code.?);
}

test "Zig initiator frames match bytes accepted by libtorrent 2.1.2 relay" {
    var drivers: [3]Driver = undefined;
    const target_ep = try Endpoint.parseLiteral("127.0.0.1:47123");
    const peers = try Peers.init(&drivers, try Endpoint.parseLiteral("127.0.0.1:47124"), target_ep);
    try peers.initiator.on_pex_peer(relay_at_initiator, target_ep, wire.pex_flag_holepunch);
    _ = try peers.initiator.on_connect_failed(target_ep, 10);
    var sink: [1]Action = undefined;
    var frame: [wire.frame_bytes_max]u8 = undefined;
    const bytes = try peers.initiator.poll(&sink)[0].encode_frame(&frame);
    const accepted = [_]u8{ 0, 0, 0, 14, 20, 4, 0, 0, 127, 0, 0, 1, 0xb8, 0x13, 0, 0, 0, 0 };
    try testing.expectEqualSlices(u8, &accepted, bytes);
}

const swarm = @import("session/swarm.zig");
const torrent_module = @import("torrent/metainfo.zig");
const tcp = @import("net/tcp.zig");
const peer_wire = @import("peer/message.zig");
const peer_handshake = @import("peer/handshake.zig");
const pex = @import("peer/pex.zig");
const extension = @import("peer/extension.zig");

const e2e_payload = "piece bytes delivered over a holepunched uTP path";
const e2e_relay_holepunch_id: u8 = 4;
const e2e_relay_pex_id: u8 = 1;
const e2e_target_holepunch_id: u8 = 7;
const e2e_initiator_peer_id: [20]u8 = @splat(0xa1);
const e2e_target_peer_id: [20]u8 = @splat(0xc3);
const e2e_relay_peer_id: [20]u8 = @splat(0xb2);
const e2e_initiator_index: u64 = 0;
const e2e_target_index: u64 = 1;
const e2e_frame_bytes_max = 4096;
const e2e_poll_ms = 30;

fn e2e_finish_us(io: Io, milliseconds: u64) !u64 {
    return try transport.awake_now_us(io) + milliseconds * 1000;
}

const Link = struct {
    stream: utp_stream.Stream,
    layout: peer_wire.Layout,
    buffer: [e2e_frame_bytes_max]u8 = undefined,
    length: usize = 0,
    output: [e2e_frame_bytes_max]u8 = undefined,

    fn write(self: *Link, bytes: []const u8) !void {
        try self.stream.write_all_until(bytes, try e2e_finish_us(self.stream.io, 3000));
    }

    fn send(self: *Link, message: peer_wire.Message) !void {
        try self.write(try peer_wire.encode(message, self.layout, &self.output));
    }

    fn exchange(self: *Link, local: peer_handshake.Handshake, first: bool) ![20]u8 {
        var bytes: [peer_handshake.handshake_bytes_len]u8 = undefined;
        const encoded = try peer_handshake.encode_handshake(local, &bytes);
        var copy: [peer_handshake.handshake_bytes_len]u8 = undefined;
        @memcpy(&copy, encoded);
        if (first) try self.write(&copy);
        try self.stream.read_all_until(&bytes, try e2e_finish_us(self.stream.io, 5000));
        if (!first) try self.write(&copy);
        const remote = try peer_handshake.decode_handshake(&bytes, .{
            .info_hash = local.info_hash,
        });
        return remote.handshake.peer_id;
    }

    fn poll(self: *Link, frame: *[e2e_frame_bytes_max]u8) !?[]const u8 {
        if (self.complete()) |length| return self.take(frame, length);
        const io = self.stream.io;
        const count = self.stream.read_some(
            self.buffer[self.length..],
            try e2e_finish_us(io, e2e_poll_ms),
        ) catch |err| {
            if (err == error.Timeout) return null;
            return err;
        };
        if (count == 0) return error.EndOfStream;
        self.length += count;
        const length = self.complete() orelse return null;
        return self.take(frame, length);
    }

    fn complete(self: *const Link) ?usize {
        if (self.length < 4) return null;
        const body = std.mem.readInt(u32, self.buffer[0..4], .big);
        if (self.length < 4 + body) return null;
        return 4 + body;
    }

    fn take(self: *Link, frame: *[e2e_frame_bytes_max]u8, length: usize) []const u8 {
        @memcpy(frame[0..length], self.buffer[0..length]);
        const rest = self.length - length;
        std.mem.copyForwards(u8, self.buffer[0..rest], self.buffer[length..self.length]);
        self.length -= length;
        return frame[0..length];
    }
};

fn extension_reserved() [8]u8 {
    var reserved: [8]u8 = @splat(0);
    reserved[5] = 0x10;
    return reserved;
}

fn holepunch_extension_id(payload: []const u8) !?u8 {
    var nodes: [64]bencode.Node = undefined;
    return wire.parse_handshake_id(payload, &nodes);
}

fn accept_shared(io: Io, mux: *utp_mux.Multiplexer, finish_us: u64) !utp_mux.Handle {
    while (true) {
        return mux.accept(io, finish_us) catch |err| {
            if (err != error.UtpMuxBusy) return err;
            try io.sleep(.fromMilliseconds(5), .awake);
            continue;
        };
    }
}

const Relay = struct {
    io: Io,
    mux: *utp_mux.Multiplexer,
    workspaces: *[2]utp_stream.Workspace,
    links: [2]Link = undefined,
    info_hash: [20]u8,
    layout: peer_wire.Layout,
    driver: Driver = undefined,
    mutex: Io.Mutex = .init,
    ready: [2]bool = @splat(false),
    endpoints: [2]?Endpoint = @splat(null),
    pex_ids: [2]u8 = @splat(0),
    pex_sent: bool = false,
    queue: [16]Action = undefined,
    queue_len: usize = 0,
    rendezvous_seen: std.atomic.Value(u32) = .init(0),
    stop: std.atomic.Value(bool) = .init(false),

    fn serve(self: *Relay, slot: u8) !void {
        const io = self.io;
        const finish_us = try e2e_finish_us(io, 25000);
        const handle = try accept_shared(io, self.mux, finish_us);
        const link = &self.links[slot];
        link.* = .{
            .stream = try utp_stream.Stream.from_multiplexer(io, handle, .{
                .timeout_ms = 25000,
                .finish_us = finish_us,
            }, &self.workspaces[slot]),
            .layout = self.layout,
        };
        defer link.stream.deinit();
        const remote = try link.exchange(.{
            .reserved = extension_reserved(),
            .info_hash = self.info_hash,
            .peer_id = e2e_relay_peer_id,
        }, false);
        const index: u64 = if (std.mem.eql(u8, &remote, &e2e_initiator_peer_id))
            e2e_initiator_index
        else if (std.mem.eql(u8, &remote, &e2e_target_peer_id))
            e2e_target_index
        else
            return error.UnexpectedPeer;
        try self.connected(index, link.stream.address);
        try link.send(.{ .extended = .{
            .id = 0,
            .payload = "d1:md12:ut_holepunchi4e6:ut_pexi1eee",
        } });
        var frame: [e2e_frame_bytes_max]u8 = undefined;
        while (!self.stop.load(.acquire)) {
            const bytes = link.poll(&frame) catch |err| {
                if (err == error.EndOfStream) return;
                return err;
            };
            if (bytes) |value| try self.receive(index, value);
            try self.flush(index, link);
        }
    }

    fn connected(self: *Relay, index: u64, address: Endpoint) !void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        try self.driver.on_peer_connected(index, address);
        self.endpoints[index] = address;
    }

    fn receive(self: *Relay, index: u64, bytes: []const u8) !void {
        const decoded = peer_wire.decode(bytes, self.layout) catch return;
        if (decoded.message != .extended) return;
        const message = decoded.message.extended;
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (message.id == 0) {
            var nodes: [64]bencode.Node = undefined;
            var state: extension.State = .{};
            try state.apply(message.payload, &nodes);
            self.pex_ids[index] = state.pex_id;
            try self.driver.on_extension_handshake(index, try holepunch_extension_id(
                message.payload,
            ));
            self.ready[index] = true;
            return;
        }
        if (message.id != e2e_relay_holepunch_id) return;
        _ = self.rendezvous_seen.fetchAdd(1, .acq_rel);
        const now_ms = try transport.awake_now_ms(self.io);
        self.driver.on_extension_message(index, message.payload, now_ms) catch {};
    }

    fn flush(self: *Relay, index: u64, link: *Link) !void {
        var frames: [4][wire.frame_bytes_max]u8 = undefined;
        var lengths: [4]usize = undefined;
        var count: usize = 0;
        var pex_payload: [128]u8 = undefined;
        var pex_bytes: ?[]const u8 = null;
        var pex_id: u8 = 0;
        {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            self.driver.tick(try transport.awake_now_ms(self.io));
            self.queue_len += self.driver.poll(self.queue[self.queue_len..]).len;
            var kept: usize = 0;
            for (self.queue[0..self.queue_len]) |action| {
                if (action == .send and action.send.peer_id == index and count < frames.len) {
                    lengths[count] = (try action.encode_frame(&frames[count])).len;
                    count += 1;
                    continue;
                }
                self.queue[kept] = action;
                kept += 1;
            }
            self.queue_len = kept;
            if (index == e2e_initiator_index and !self.pex_sent and self.ready[0] and
                self.ready[1] and self.pex_ids[0] != 0)
            {
                pex_bytes = try pex.encode(.{ .added = &.{.{
                    .address = self.endpoints[e2e_target_index].?,
                    .flags = 0x1c,
                }} }, &pex_payload);
                pex_id = self.pex_ids[0];
                self.pex_sent = true;
            }
        }
        for (frames[0..count], lengths[0..count]) |*frame, length| {
            try link.write(frame[0..length]);
        }
        const payload = pex_bytes orelse return;
        try link.send(.{ .extended = .{ .id = pex_id, .payload = payload } });
    }
};

const Target = struct {
    io: Io,
    mux: *utp_mux.Multiplexer,
    workspaces: *[3]utp_stream.Workspace,
    relay_link: Link = undefined,
    peer_link: Link = undefined,
    relay_endpoint: Endpoint,
    info_hash: [20]u8,
    layout: peer_wire.Layout,
    driver: Driver = undefined,
    dials: std.atomic.Value(u32) = .init(0),
    opener: ?Io.Future(void) = null,
    served_bytes: std.atomic.Value(u64) = .init(0),
    stop: std.atomic.Value(bool) = .init(false),

    fn relay_session(self: *Target) !void {
        const io = self.io;
        const finish_us = try e2e_finish_us(io, 25000);
        const handle = try transport.reserve(io, self.mux, .{
            .endpoint = self.relay_endpoint,
            .finish_us = finish_us,
            .timeout_ms = 5000,
        });
        self.relay_link = .{
            .stream = try utp_stream.Stream.connect_multiplexer(io, handle, .{
                .timeout_ms = 25000,
                .finish_us = finish_us,
            }, &self.workspaces[0]),
            .layout = self.layout,
        };
        const link = &self.relay_link;
        defer link.stream.deinit();
        _ = try link.exchange(.{
            .reserved = extension_reserved(),
            .info_hash = self.info_hash,
            .peer_id = e2e_target_peer_id,
        }, true);
        self.driver.init(.{ .accept_unsolicited_connect = true });
        try self.driver.on_peer_connected(0, self.relay_endpoint);
        try link.send(.{ .extended = .{ .id = 0, .payload = "d1:md12:ut_holepunchi7eee" } });
        var frame: [e2e_frame_bytes_max]u8 = undefined;
        while (!self.stop.load(.acquire)) {
            const bytes = link.poll(&frame) catch |err| {
                if (err == error.EndOfStream) return;
                return err;
            };
            if (bytes) |value| try self.receive(value);
            try self.drain(link);
        }
    }

    fn receive(self: *Target, bytes: []const u8) !void {
        const decoded = peer_wire.decode(bytes, self.layout) catch return;
        if (decoded.message != .extended) return;
        const message = decoded.message.extended;
        if (message.id == 0)
            return self.driver.on_extension_handshake(0, try holepunch_extension_id(
                message.payload,
            ));
        if (message.id != e2e_target_holepunch_id) return;
        const now_ms = try transport.awake_now_ms(self.io);
        self.driver.on_extension_message(0, message.payload, now_ms) catch {};
    }

    fn drain(self: *Target, link: *Link) !void {
        self.driver.tick(try transport.awake_now_ms(self.io));
        var sink: [4]Action = undefined;
        for (self.driver.poll(&sink)) |action| switch (action) {
            .send => {
                var frame: [wire.frame_bytes_max]u8 = undefined;
                try link.write(try action.encode_frame(&frame));
            },
            .dial => |dial| {
                _ = self.dials.fetchAdd(1, .acq_rel);
                if (self.opener == null) {
                    self.opener = try self.io.concurrent(Target.open_path, .{ self, dial });
                }
            },
            .failed => {},
        };
    }

    fn open_path(self: *Target, dial: Action.Dial) void {
        const plan = transport.plan(dial, transport.awake_now_us(self.io) catch return) catch
            return;
        var stream = transport.dial(self.io, self.mux, plan, &self.workspaces[1]) catch return;
        stream.deinit();
    }

    fn serve_piece(self: *Target) !void {
        const io = self.io;
        const finish_us = try e2e_finish_us(io, 25000);
        const handle = try self.mux.accept(io, finish_us);
        self.peer_link = .{
            .stream = try utp_stream.Stream.from_multiplexer(io, handle, .{
                .timeout_ms = 25000,
                .finish_us = finish_us,
                .close_on_eof = true,
            }, &self.workspaces[2]),
            .layout = self.layout,
        };
        const link = &self.peer_link;
        defer link.stream.deinit();
        _ = try link.exchange(.{
            .info_hash = self.info_hash,
            .peer_id = e2e_target_peer_id,
        }, false);
        var bits = [_]u8{0x80};
        try link.send(.{ .bitfield = &bits });
        var frame: [e2e_frame_bytes_max]u8 = undefined;
        while (!self.stop.load(.acquire)) {
            const bytes = link.poll(&frame) catch |err| {
                if (err == error.EndOfStream) return;
                return err;
            };
            const decoded = peer_wire.decode(bytes orelse continue, self.layout) catch continue;
            switch (decoded.message) {
                .interested => try link.send(.unchoke),
                .request => |request| try self.upload(link, request),
                else => {},
            }
        }
    }

    fn upload(self: *Target, link: *Link, request: peer_wire.Request) !void {
        const end = request.begin_bytes + request.length_bytes;
        if (request.piece_index != 0 or end > e2e_payload.len) return error.UnexpectedRequest;
        try link.send(.{ .piece = .{
            .piece_index = 0,
            .begin_bytes = request.begin_bytes,
            .block = e2e_payload[request.begin_bytes..end],
        } });
        _ = self.served_bytes.fetchAdd(request.length_bytes, .acq_rel);
    }
};

const E2e = struct {
    relay_mux: *utp_mux.Multiplexer,
    initiator_mux: *utp_mux.Multiplexer,
    target_mux: *utp_mux.Multiplexer,
    relay_workspaces: *[2]utp_stream.Workspace,
    target_workspaces: *[3]utp_stream.Workspace,
    relay: *Relay,
    target: *Target,
    swarm_workspace: *swarm.Workspace,

    fn init(self: *E2e, io: Io) !void {
        self.relay_mux = try testing.allocator.create(utp_mux.Multiplexer);
        self.initiator_mux = try testing.allocator.create(utp_mux.Multiplexer);
        self.target_mux = try testing.allocator.create(utp_mux.Multiplexer);
        self.relay_workspaces = try testing.allocator.create([2]utp_stream.Workspace);
        self.target_workspaces = try testing.allocator.create([3]utp_stream.Workspace);
        self.relay = try testing.allocator.create(Relay);
        self.target = try testing.allocator.create(Target);
        self.swarm_workspace = try testing.allocator.create(swarm.Workspace);
        const workspace = self.swarm_workspace;
        workspace.picker.reset();
        @memset(&workspace.verified, 0);
        @memset(&workspace.share_allowed, 0);
        in_place.assign_defaults(@TypeOf(workspace.smart_ban), &workspace.smart_ban);
        workspace.trackers.reset();
        const finish_us = try e2e_finish_us(io, 40000);
        const loopback: Endpoint = .{ .ip4 = .loopback(0) };
        for ([_]*utp_mux.Multiplexer{ self.relay_mux, self.initiator_mux }) |mux| {
            in_place.assign_defaults(utp_mux.Multiplexer, mux);
            try mux.start(io, .{ .address = loopback, .finish_us = finish_us });
        }
        in_place.assign_defaults(utp_mux.Multiplexer, self.target_mux);
        try self.target_mux.start(io, .{
            .address = loopback,
            .finish_us = finish_us,
            .inbound_filter = .solicited_only,
        });
    }

    fn deinit(self: *E2e, io: Io) void {
        self.relay_mux.stop(io) catch {};
        self.initiator_mux.stop(io) catch {};
        self.target_mux.stop(io) catch {};
        testing.allocator.destroy(self.swarm_workspace);
        testing.allocator.destroy(self.target);
        testing.allocator.destroy(self.relay);
        testing.allocator.destroy(self.target_workspaces);
        testing.allocator.destroy(self.relay_workspaces);
        testing.allocator.destroy(self.target_mux);
        testing.allocator.destroy(self.initiator_mux);
        testing.allocator.destroy(self.relay_mux);
    }
};

const E2eTorrent = struct {
    info: [256]u8 = undefined,
    nodes: [32]bencode.Node = undefined,
    files: [1]torrent_module.File = undefined,
    paths: [1]bencode.Span = undefined,

    fn parse(self: *E2eTorrent) !torrent_module.Torrent {
        var hash: [20]u8 = undefined;
        std.crypto.hash.Sha1.hash(e2e_payload, &hash, .{});
        const info = try std.fmt.bufPrint(
            &self.info,
            "d6:lengthi{d}e4:name1:x12:piece lengthi16384e6:pieces20:{s}e",
            .{ e2e_payload.len, hash },
        );
        return torrent_module.parse_info(info, .{
            .nodes = &self.nodes,
            .files = &self.files,
            .path_components = &self.paths,
        });
    }
};

fn start_harness(e2e: *E2e, io: Io, torrent: torrent_module.Torrent) !void {
    const layout = try tcp.layout_for(torrent);
    e2e.relay.* = .{
        .io = io,
        .mux = e2e.relay_mux,
        .workspaces = e2e.relay_workspaces,
        .info_hash = torrent.info_hash,
        .layout = layout,
    };
    e2e.relay.driver.init(.{});
    e2e.target.* = .{
        .io = io,
        .mux = e2e.target_mux,
        .workspaces = e2e.target_workspaces,
        .relay_endpoint = try e2e.relay_mux.address(io),
        .info_hash = torrent.info_hash,
        .layout = layout,
    };
}

fn run_initiator(e2e: *E2e, io: Io, torrent: torrent_module.Torrent, file: Io.File) !void {
    const relay_endpoint = try e2e.relay_mux.address(io);
    const self_endpoints = [_]Endpoint{try e2e.initiator_mux.address(io)};
    try swarm.transfer(io, torrent, .{
        .storage = .{ .single = file },
        .peers = &.{relay_endpoint},
        .peer_id = e2e_initiator_peer_id,
        .deadline_ms = Io.Clock.awake.now(io).toMilliseconds() + 30000,
        .peer_timeout_ms = 1500,
        .transport = .utp,
        .holepunch = .{
            .multiplexer = e2e.initiator_mux,
            .self_endpoints = &self_endpoints,
        },
    }, e2e.swarm_workspace);
}

test "BEP55 end to end: Zig swarm holepunches a NAT-filtered Zig peer through a Zig relay" {
    const io = testing_io;
    var e2e: E2e = undefined;
    try e2e.init(io);
    defer e2e.deinit(io);
    var parsed: E2eTorrent = .{};
    const torrent = try parsed.parse();
    try start_harness(&e2e, io, torrent);
    var relay_first = try io.concurrent(Relay.serve, .{ e2e.relay, 0 });
    defer _ = relay_first.cancel(io) catch {};
    var relay_second = try io.concurrent(Relay.serve, .{ e2e.relay, 1 });
    defer _ = relay_second.cancel(io) catch {};
    var target_relay = try io.concurrent(Target.relay_session, .{e2e.target});
    defer _ = target_relay.cancel(io) catch {};
    var target_serve = try io.concurrent(Target.serve_piece, .{e2e.target});
    defer _ = target_serve.cancel(io) catch {};
    defer if (e2e.target.opener) |*opener| opener.cancel(io);
    var temporary = testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "data", .{ .read = true });
    defer file.close(io);
    try run_initiator(&e2e, io, torrent, file);
    e2e.relay.stop.store(true, .release);
    e2e.target.stop.store(true, .release);
    var actual: [e2e_payload.len]u8 = undefined;
    try testing.expectEqual(actual.len, try file.readPositionalAll(io, &actual, 0));
    try testing.expectEqualStrings(e2e_payload, &actual);
    try testing.expectEqual(@as(u64, e2e_payload.len), e2e.target.served_bytes.load(.acquire));
    try testing.expect(e2e.relay.rendezvous_seen.load(.acquire) >= 1);
    try testing.expect(e2e.target.dials.load(.acquire) >= 1);
    try testing.expect(e2e.target_mux.snapshot(io).filtered >= 1);
    try testing.expectEqual(@as(u64, 0), e2e.initiator_mux.snapshot(io).filtered);
}

const v2_download = @import("session/v2_download.zig");
const torrent_v2 = @import("torrent/metainfo_v2.zig");

const V2Torrent = struct {
    source: [256]u8 = undefined,
    nodes: [32]bencode.Node = undefined,
    files: [1]torrent_v2.File = undefined,
    paths: [2]bencode.Span = undefined,

    fn parse(self: *V2Torrent) !torrent_v2.Torrent {
        var root: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(e2e_payload, &root, .{});
        var writer: Io.Writer = .fixed(&self.source);
        try writer.print("d4:infod9:file treed1:xd0:d6:lengthi{d}e11:pieces root32:", .{
            e2e_payload.len,
        });
        try writer.writeAll(&root);
        try writer.writeAll("eee12:meta versioni2e4:name1:v12:piece lengthi16384ee");
        try writer.writeAll("12:piece layersdee");
        return torrent_v2.parse(writer.buffered(), .{
            .nodes = &self.nodes,
            .files = &self.files,
            .path_components = &self.paths,
        });
    }
};

const V2Initiator = struct {
    scratch: *v2_download.Workspace,
    pex_nodes: []bencode.Node,
    output: [4096]u8 = undefined,

    fn run(
        self: *V2Initiator,
        e2e: *E2e,
        io: Io,
        torrent: torrent_v2.Torrent,
        parent: []const u8,
    ) !void {
        const relay_endpoint = try e2e.relay_mux.address(io);
        const self_endpoints = [_]Endpoint{try e2e.initiator_mux.address(io)};
        try v2_download.fetch(io, torrent, .{
            .address = relay_endpoint,
            .output_path = try std.fmt.bufPrint(&self.output, "{s}/out", .{parent}),
            .timeout_ms = 30000,
            .peer_timeout_ms = 1500,
            .peer_id = e2e_initiator_peer_id,
            .transport = .utp,
            .pex_nodes = self.pex_nodes,
            .holepunch = .{
                .multiplexer = e2e.initiator_mux,
                .self_endpoints = &self_endpoints,
            },
        }, self.scratch);
    }
};

fn read_v2_output(io: Io, directory: Io.Dir, output: []u8) ![]const u8 {
    const file = directory.openFile(io, "out/x", .{}) catch
        try directory.openFile(io, "out", .{});
    defer file.close(io);
    return output[0..try file.readPositionalAll(io, output, 0)];
}

test "BEP55 end to end: Zig v2 download holepunches a NAT-filtered Zig peer through a Zig relay" {
    const io = testing_io;
    var e2e: E2e = undefined;
    try e2e.init(io);
    defer e2e.deinit(io);
    var parsed: V2Torrent = .{};
    const torrent = try parsed.parse();
    const layout = try @import("torrent/v2_layout.zig").layout_for_native(torrent);
    e2e.relay.* = .{
        .io = io,
        .mux = e2e.relay_mux,
        .workspaces = e2e.relay_workspaces,
        .info_hash = torrent.info_hash[0..20].*,
        .layout = layout,
    };
    e2e.relay.driver.init(.{});
    e2e.target.* = .{
        .io = io,
        .mux = e2e.target_mux,
        .workspaces = e2e.target_workspaces,
        .relay_endpoint = try e2e.relay_mux.address(io),
        .info_hash = torrent.info_hash[0..20].*,
        .layout = layout,
    };
    var relay_first = try io.concurrent(Relay.serve, .{ e2e.relay, 0 });
    defer _ = relay_first.cancel(io) catch {};
    var relay_second = try io.concurrent(Relay.serve, .{ e2e.relay, 1 });
    defer _ = relay_second.cancel(io) catch {};
    var target_relay = try io.concurrent(Target.relay_session, .{e2e.target});
    defer _ = target_relay.cancel(io) catch {};
    var target_serve = try io.concurrent(Target.serve_piece, .{e2e.target});
    defer _ = target_serve.cancel(io) catch {};
    defer if (e2e.target.opener) |*opener| opener.cancel(io);
    var temporary = testing.tmpDir(.{});
    defer temporary.cleanup();
    var parent: [4096]u8 = undefined;
    const parent_len = try temporary.dir.realPath(io, &parent);
    const nodes = try testing.allocator.alloc(bencode.Node, 2048);
    defer testing.allocator.free(nodes);
    var initiator: V2Initiator = .{
        .scratch = try testing.allocator.create(v2_download.Workspace),
        .pex_nodes = nodes,
    };
    defer testing.allocator.destroy(initiator.scratch);
    try initiator.run(&e2e, io, torrent, parent[0..parent_len]);
    e2e.relay.stop.store(true, .release);
    e2e.target.stop.store(true, .release);
    var actual: [e2e_payload.len]u8 = undefined;
    try testing.expectEqualStrings(e2e_payload, try read_v2_output(io, temporary.dir, &actual));
    try testing.expectEqual(@as(u64, e2e_payload.len), e2e.target.served_bytes.load(.acquire));
    try testing.expect(e2e.relay.rendezvous_seen.load(.acquire) >= 1);
    try testing.expect(e2e.target.dials.load(.acquire) >= 1);
    try testing.expect(e2e.target_mux.snapshot(io).filtered >= 1);
    try testing.expectEqual(@as(u64, 0), e2e.initiator_mux.snapshot(io).filtered);
}
