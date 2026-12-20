const std = @import("std");
const testing_io = @import("io/testing.zig").io();
const fixture = @import("rtc_tracker_fixture.zig");
const rtc_peer = @import("session/rtc_peer.zig");
const peer_module = @import("net/webrtc/peer.zig");
const signaling = @import("net/webrtc/native_signaling.zig");
const browser_seed = @import("session/browser_seed.zig");
const browser_download = @import("session/browser_download.zig");
const Io = std.Io;

const piece_bytes = 32768;
const content_bytes = 196613;
const torrent_bytes_max = 4096;
const finish_ms = 30000;

const Setup = struct {
    tracker: fixture.Tracker,
    stun: fixture.Stun,
    seed_space: rtc_peer.Workspace,
    download_space: rtc_peer.Workspace,
    seed_session: browser_seed.Workspace,
    download_session: browser_download.Workspace,
    content: [content_bytes]u8,
    received: [content_bytes]u8,
    torrent: [torrent_bytes_max]u8,
    torrent_length: usize,
    url: [64]u8,
    url_length: usize,

    fn create(io: Io) !*Setup {
        const setup = try std.testing.allocator.create(Setup);
        errdefer std.testing.allocator.destroy(setup);
        for (&setup.content, 0..) |*byte, index| byte.* = @truncate(index * 13 + 17);
        @memset(&setup.received, 0);
        try setup.encode_torrent();
        try setup.tracker.init(io);
        errdefer setup.tracker.stop();
        try setup.tracker.start();
        const port = setup.tracker.address().getPort();
        const url = try std.fmt.bufPrint(&setup.url, "ws://127.0.0.1:{d}/announce", .{port});
        setup.url_length = url.len;
        return setup;
    }

    fn destroy(self: *Setup) void {
        self.tracker.stop();
        std.testing.allocator.destroy(self);
    }

    fn encode_torrent(self: *Setup) !void {
        var writer: Io.Writer = .fixed(&self.torrent);
        try writer.print("d4:infod6:lengthi{d}e4:name7:rtc.bin12:piece lengthi{d}e6:pieces", .{
            content_bytes, piece_bytes,
        });
        const pieces = (content_bytes + piece_bytes - 1) / piece_bytes;
        try writer.print("{d}:", .{pieces * 20});
        var offset: usize = 0;
        while (offset < content_bytes) : (offset += piece_bytes) {
            var hash: [20]u8 = undefined;
            const end = @min(content_bytes, offset + piece_bytes);
            std.crypto.hash.Sha1.hash(self.content[offset..end], &hash, .{});
            try writer.writeAll(&hash);
        }
        try writer.writeAll("ee");
        self.torrent_length = writer.end;
    }

    fn endpoint(self: *const Setup) signaling.Endpoint {
        return .{
            .url = self.url[0..self.url_length],
            .address = self.tracker.address(),
            .provenance = .configured,
            .routing = .direct_public,
            .scope = .public_v1,
        };
    }
};

const Plan = struct {
    seed_impairment: rtc_peer.Impairment = .{},
    download_impairment: rtc_peer.Impairment = .{},
    reflexive: bool = false,
    close_after_connect: bool = false,
    dead_tracker_first: bool = false,
};

fn deadline(io: Io, milliseconds: i64) Io.Timeout {
    return .{ .deadline = .{
        .clock = .awake,
        .raw = Io.Clock.awake.now(io).addDuration(.fromMilliseconds(milliseconds)),
    } };
}

fn now_ms(io: Io) u64 {
    return @intCast(@max(0, Io.Clock.awake.now(io).toMilliseconds()));
}

const SeedTask = struct {
    setup: *Setup,
    io: Io,
    plan: Plan,
    finish: Io.Timeout,
    peer_id: [20]u8 = @splat(0x53),
    identity: ?rtc_peer.Identity = null,
    discovery: rtc_peer.Discovery = undefined,
    statistics: rtc_peer.Statistics = .{},
    uploaded_bytes: u64 = 0,
    failure: ?anyerror = null,

    fn run(self: *SeedTask) Io.Cancelable!void {
        self.execute() catch |err| {
            self.failure = err;
            if (err == error.Canceled) return error.Canceled;
        };
    }

    fn execute(self: *SeedTask) !void {
        const setup = self.setup;
        var session: browser_seed.Session = .{};
        defer session.cancel();
        try session.init(&setup.seed_session, setup.torrent[0..setup.torrent_length], .{
            .peer_id = self.peer_id,
            .now_ms = now_ms(self.io),
            .deadline_ms = @intCast(self.finish.deadline.raw.toMilliseconds()),
        });
        while (session.action() == .read)
            try rtc_peer.supply_seed(&session, &setup.content, now_ms(self.io));
        if (session.action() != .ready) return session.failure orelse error.SeedNotReady;
        const endpoints = [1]signaling.Endpoint{setup.endpoint()};
        try self.discovery.start(self.io, &setup.seed_space, .{
            .trackers = &endpoints,
            .info_hash = session.torrent.info_hash,
            .peer_id = self.peer_id,
            .identity = self.identity,
            .role = .seed,
            .bind = .{ .ip4 = .loopback(0) },
            .stun_server = if (self.plan.reflexive) setup.stun.socket.address else null,
            .finish = self.finish,
            .impairment = self.plan.seed_impairment,
        });
        defer self.discovery.cancel();
        const stream = try self.discovery.connect();
        try rtc_peer.serve_seed(&session, stream, &setup.content, self.discovery.remote_peer_id);
        _ = try self.discovery.drain(0);
        self.statistics = self.discovery.statistics();
        self.uploaded_bytes = session.uploaded_bytes;
        try self.discovery.finish(.{ .left_bytes = 0, .uploaded_bytes = session.uploaded_bytes });
    }
};

const Outcome = struct {
    seed: rtc_peer.Statistics,
    download: rtc_peer.Statistics,
    seed_failure: ?anyerror,
    download_failure: ?anyerror,
    reflexive: ?Io.net.IpAddress,
    stun_port: u16 = 0,
    stun_answered: u32 = 0,
};

fn transfer(plan: Plan) !Outcome {
    const io = testing_io;
    const setup = try Setup.create(io);
    defer setup.destroy();
    if (plan.reflexive) {
        try setup.stun.init(io, null);
        setup.stun.mapped = setup.stun.socket.address;
        try setup.stun.start();
    }
    defer if (plan.reflexive) setup.stun.stop();
    const finish = deadline(io, finish_ms);
    var seed: SeedTask = .{ .setup = setup, .io = io, .plan = plan, .finish = finish };
    var future = try io.concurrent(SeedTask.run, .{&seed});
    defer future.cancel(io) catch {};
    try setup.tracker.wait_registered(1, 10000);
    var outcome: Outcome = .{
        .seed = .{},
        .download = .{},
        .seed_failure = null,
        .download_failure = null,
        .reflexive = null,
    };
    var discovery: rtc_peer.Discovery = undefined;
    outcome.download_failure = run_download(setup, plan, finish, &discovery, &outcome);
    try future.await(io);
    outcome.seed = seed.statistics;
    outcome.seed_failure = seed.failure;
    if (plan.reflexive) {
        outcome.stun_port = setup.stun.socket.address.getPort();
        outcome.stun_answered = setup.stun.answered.load(.acquire);
    }
    if (outcome.download_failure == null) {
        try std.testing.expectEqualSlices(u8, &setup.content, &setup.received);
        try std.testing.expectEqual(@as(u64, content_bytes), seed.uploaded_bytes);
        const counters = &setup.tracker.counters;
        try std.testing.expectEqual(@as(u32, 1), counters.offers_relayed.load(.acquire));
        try std.testing.expectEqual(@as(u32, 1), counters.answers_relayed.load(.acquire));
    }
    return outcome;
}

fn run_download(
    setup: *Setup,
    plan: Plan,
    finish: Io.Timeout,
    discovery: *rtc_peer.Discovery,
    outcome: *Outcome,
) ?anyerror {
    download(setup, plan, finish, discovery, outcome) catch |err| return err;
    return null;
}

fn download(
    setup: *Setup,
    plan: Plan,
    finish: Io.Timeout,
    discovery: *rtc_peer.Discovery,
    outcome: *Outcome,
) !void {
    const io = testing_io;
    const peer_id: [20]u8 = @splat(0x44);
    var session: browser_download.Session = .{};
    defer session.cancel();
    try session.init(&setup.download_session, setup.torrent[0..setup.torrent_length], .{
        .peer_id = peer_id,
        .now_ms = now_ms(io),
        .timeout_ms = finish_ms,
    });
    const dead: signaling.Endpoint = .{
        .url = "ws://127.0.0.1:9/announce",
        .address = .{ .ip4 = .loopback(9) },
        .provenance = .configured,
        .routing = .direct_public,
        .scope = .public_v1,
    };
    const endpoints = [2]signaling.Endpoint{ dead, setup.endpoint() };
    try discovery.start(io, &setup.download_space, .{
        .trackers = if (plan.dead_tracker_first) &endpoints else endpoints[1..],
        .info_hash = session.info_hash,
        .peer_id = peer_id,
        .role = .download,
        .left_bytes = content_bytes,
        .bind = .{ .ip4 = .loopback(0) },
        .stun_server = if (plan.reflexive) setup.stun.socket.address else null,
        .finish = finish,
        .impairment = plan.download_impairment,
    });
    defer discovery.cancel();
    outcome.reflexive = discovery.reflexive;
    if (plan.dead_tracker_first) try std.testing.expectEqual(@as(u8, 1), discovery.tracker_index);
    const stream = try discovery.connect();
    if (plan.close_after_connect) {
        discovery.peer.close();
        return error.TestClosedAfterConnect;
    }
    try rtc_peer.download(&session, stream, &setup.received, discovery.remote_peer_id);
    _ = try discovery.drain(rtc_peer.linger_ms_default);
    outcome.download = discovery.statistics();
    try discovery.finish(.{
        .left_bytes = 0,
        .downloaded_bytes = content_bytes,
        .uploaded_bytes = 0,
    });
}

test "rtc transfer: native seed and downloader exchange a v1 torrent over WS signaling" {
    const outcome = try transfer(.{ .dead_tracker_first = true });
    try std.testing.expectEqual(@as(?anyerror, null), outcome.download_failure);
    try std.testing.expectEqual(@as(?anyerror, null), outcome.seed_failure);
    try std.testing.expect(outcome.seed.sent > 0 and outcome.download.received > 0);
}

test "rtc transfer: loss and reordering on both UDP paths still deliver exact bytes" {
    const outcome = try transfer(.{
        .seed_impairment = .{ .drop_every = 13, .hold_every = 7 },
        .download_impairment = .{ .drop_every = 11, .hold_every = 5 },
    });
    try std.testing.expectEqual(@as(?anyerror, null), outcome.download_failure);
    try std.testing.expectEqual(@as(?anyerror, null), outcome.seed_failure);
    try std.testing.expect(outcome.seed.dropped > 0 and outcome.seed.reordered > 0);
    try std.testing.expect(outcome.download.dropped > 0 and outcome.download.reordered > 0);
    try std.testing.expect(outcome.seed.retransmitted > 0);
}

test "rtc transfer: server reflexive candidates pointing at a hostile endpoint are survived" {
    const outcome = try transfer(.{ .reflexive = true });
    try std.testing.expectEqual(@as(?anyerror, null), outcome.download_failure);
    try std.testing.expectEqual(@as(?anyerror, null), outcome.seed_failure);
    const mapped = outcome.reflexive orelse return error.TestNoReflexive;
    try std.testing.expectEqual(outcome.stun_port, mapped.getPort());
    try std.testing.expect(outcome.stun_answered >= 2);
}

test "rtc transfer: peer close after establishment fails the seed explicitly" {
    const outcome = try transfer(.{ .close_after_connect = true });
    const expected: ?anyerror = error.TestClosedAfterConnect;
    try std.testing.expectEqual(expected, outcome.download_failure);
    try std.testing.expectEqual(@as(?anyerror, error.RtcClosed), outcome.seed_failure);
}

test "rtc transfer: cancellation while awaiting an offer erases tracker workspace" {
    const io = testing_io;
    const setup = try Setup.create(io);
    defer setup.destroy();
    var seed: SeedTask = .{
        .setup = setup,
        .io = io,
        .plan = .{},
        .finish = deadline(io, finish_ms),
    };
    var future = try io.concurrent(SeedTask.run, .{&seed});
    try setup.tracker.wait_registered(1, 10000);
    const started = now_ms(io);
    try std.testing.expectError(error.Canceled, future.cancel(io));
    try std.testing.expect(now_ms(io) - started < 2000);
    try std.testing.expectEqual(@as(?anyerror, error.Canceled), seed.failure);
    try std.testing.expectEqual(rtc_peer.Phase.canceled, seed.discovery.phase);
    try std.testing.expect(std.mem.allEqual(u8, std.mem.asBytes(&setup.seed_space.tracker), 0));
    try std.testing.expect(std.mem.allEqual(u8, &setup.seed_space.peer.local, 0));
}

test "rtc transfer: a seed declines its own engine's offer and serves the next peer" {
    const io = testing_io;
    const setup = try Setup.create(io);
    defer setup.destroy();
    const identity: rtc_peer.Identity = .{ .key = @splat(9) };
    const finish = deadline(io, finish_ms);
    var seed: SeedTask = .{
        .setup = setup,
        .io = io,
        .plan = .{},
        .finish = finish,
        .identity = identity,
    };
    var future = try io.concurrent(SeedTask.run, .{&seed});
    defer future.cancel(io) catch {};
    try setup.tracker.wait_registered(1, 10000);
    var info_hash: [20]u8 = undefined;
    @memcpy(&info_hash, &setup.tracker.clients[0].info_hash);
    const endpoints = [1]signaling.Endpoint{setup.endpoint()};
    var sibling: rtc_peer.Discovery = undefined;
    const started = now_ms(io);
    try sibling.start(io, &setup.download_space, .{
        .trackers = &endpoints,
        .info_hash = info_hash,
        .peer_id = identity.peer_id(io, info_hash),
        .identity = identity,
        .role = .download,
        .left_bytes = content_bytes,
        .bind = .{ .ip4 = .loopback(0) },
        .answer_ms = 300,
        .finish = finish,
    });
    try std.testing.expectError(error.Timeout, sibling.connect());
    try std.testing.expect(now_ms(io) - started < 5000);
    var discovery: rtc_peer.Discovery = undefined;
    var outcome: Outcome = .{
        .seed = .{},
        .download = .{},
        .seed_failure = null,
        .download_failure = null,
        .reflexive = null,
    };
    try download(setup, .{}, finish, &discovery, &outcome);
    try future.await(io);
    try std.testing.expectEqual(@as(?anyerror, null), seed.failure);
    try std.testing.expectEqualSlices(u8, &setup.content, &setup.received);
    const answered = setup.tracker.counters.answers_relayed.load(.acquire);
    try std.testing.expectEqual(@as(u32, 1), answered);
}

test "rtc transfer: engine identities are recognized per torrent only" {
    const io = testing_io;
    const identity: rtc_peer.Identity = .{ .key = @splat(9) };
    const other: rtc_peer.Identity = .{ .key = @splat(8) };
    const peer_id = identity.peer_id(io, @splat(1));
    try std.testing.expect(identity.owns(@splat(1), peer_id));
    try std.testing.expect(!identity.owns(@splat(2), peer_id));
    try std.testing.expect(!other.owns(@splat(1), peer_id));
    const second = identity.peer_id(io, @splat(1));
    try std.testing.expect(!std.mem.eql(u8, &peer_id, &second));
}

test "rtc transfer: admission bounds reject before any network work" {
    const io = testing_io;
    const space = try std.testing.allocator.create(rtc_peer.Workspace);
    defer std.testing.allocator.destroy(space);
    var discovery: rtc_peer.Discovery = undefined;
    const endpoint: signaling.Endpoint = .{
        .url = "ws://127.0.0.1:9/announce",
        .address = .{ .ip4 = .loopback(9) },
        .provenance = .configured,
        .routing = .direct_public,
        .scope = .public_v1,
    };
    var options: rtc_peer.Options = .{
        .trackers = &.{},
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .role = .seed,
        .bind = .{ .ip4 = .loopback(0) },
        .finish = deadline(io, 5000),
    };
    try std.testing.expectError(error.RtcTrackerRequired, discovery.start(io, space, options));
    const many: [rtc_peer.trackers_max + 1]signaling.Endpoint = @splat(endpoint);
    options.trackers = &many;
    try std.testing.expectError(error.RtcTrackersFull, discovery.start(io, space, options));
    options.trackers = many[0..1];
    options.finish = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(5) } };
    try std.testing.expectError(error.RtcDeadlineRequired, discovery.start(io, space, options));
    options.finish = deadline(io, 120000);
    try std.testing.expectError(error.InvalidTimeout, discovery.start(io, space, options));
    options.finish = deadline(io, 5000);
    try std.testing.expectError(error.ConnectionRefused, discovery.start(io, space, options));
    try std.testing.expectEqual(rtc_peer.Phase.canceled, discovery.phase);
    try std.testing.expect(!discovery.socket_open and !discovery.peer_open);
}

const DirectPeer = struct {
    peer: peer_module.Peer = undefined,
    space: *peer_module.Workspace,
    socket: Io.net.Socket,
    entropy: peer_module.Entropy = undefined,
    failure: ?anyerror = null,

    fn establish(self: *DirectPeer) Io.Cancelable!void {
        _ = self.peer.establish() catch |err| {
            self.failure = err;
            if (err == error.Canceled) return error.Canceled;
        };
    }
};

test "rtc transfer: the public ICE ufrag shares no entropy with the ICE password" {
    const io = testing_io;
    const space = try std.testing.allocator.create(peer_module.Workspace);
    defer std.testing.allocator.destroy(space);
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const socket = try address.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer socket.close(io);
    var entropy: peer_module.Entropy = undefined;
    for (&entropy, 0..) |*row, index| {
        for (row, 0..) |*byte, offset| byte.* = @truncate(index * 32 + offset + 1);
    }
    var peer: peer_module.Peer = undefined;
    try peer.init(io, space, .{
        .socket = socket,
        .finish = deadline(io, 5000),
        .entropy = &entropy,
    });
    defer peer.cancel();
    const offer = try peer.offer();
    var lines: [3][80]u8 = undefined;
    const ufrag = try std.fmt.bufPrint(&lines[0], "a=ice-ufrag:{x}\r", .{entropy[1][0..4]});
    const password = try std.fmt.bufPrint(&lines[1], "a=ice-pwd:{x}\r", .{entropy[1][4..32]});
    const leaked = try std.fmt.bufPrint(&lines[2], "a=ice-pwd:{x}", .{entropy[1][0..4]});
    try std.testing.expect(std.mem.indexOf(u8, offer, ufrag) != null);
    try std.testing.expect(std.mem.indexOf(u8, offer, password) != null);
    try std.testing.expect(std.mem.indexOf(u8, offer, leaked) == null);
}

test "rtc transfer: total datagram loss ends at the absolute deadline with explicit errors" {
    const io = testing_io;
    var spaces: [2]*peer_module.Workspace = undefined;
    for (&spaces) |*space| space.* = try std.testing.allocator.create(peer_module.Workspace);
    defer for (spaces) |space| std.testing.allocator.destroy(space);
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var peers: [2]DirectPeer = undefined;
    const finish = deadline(io, 1500);
    for (&peers, spaces) |*direct, space| {
        direct.* = .{
            .space = space,
            .socket = try address.bind(io, .{ .mode = .dgram, .protocol = .udp }),
        };
        io.random(std.mem.asBytes(&direct.entropy));
        try direct.peer.init(io, space, .{
            .socket = direct.socket,
            .finish = finish,
            .entropy = &direct.entropy,
            .impairment = .{ .drop_every = 1 },
        });
    }
    defer for (&peers) |*direct| {
        direct.peer.cancel();
        direct.socket.close(io);
    };
    const offer = try peers[0].peer.offer();
    const answer = try peers[1].peer.answer(offer);
    try peers[0].peer.accept_answer(answer);
    try std.testing.expectError(error.RtcPeerNotOffered, peers[1].peer.accept_answer(answer));
    var future = try io.concurrent(DirectPeer.establish, .{&peers[1]});
    defer future.cancel(io) catch {};
    peers[0].establish() catch {};
    try future.await(io);
    for (&peers) |*direct| {
        const failure = direct.failure orelse return error.TestUnexpectedSuccess;
        try std.testing.expect(failure == error.Timeout or failure == error.IceTimeout or
            failure == error.DtlsHandshakeTimeout);
        try std.testing.expectEqual(peer_module.Phase.closed, direct.peer.phase);
    }
    try std.testing.expect(now_ms(io) >= @as(u64, @intCast(finish.deadline.raw.toMilliseconds())));
}
