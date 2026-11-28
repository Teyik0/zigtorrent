const std = @import("std");
const signaling = @import("../net/webrtc/native_signaling.zig");
const peer_module = @import("../net/webrtc/peer.zig");
const socket_gather = @import("../net/ice/socket_gather.zig");
const chain = @import("../crypto/chain.zig");
const browser_seed = @import("browser_seed.zig");
const browser_download = @import("browser_download.zig");
const handshake = @import("../peer/handshake.zig");
const turn = @import("../net/turn/client.zig");
const Io = std.Io;

pub const trackers_max = 4;
pub const gather_timeout_ms_max = 3000;
pub const leave_timeout_ms = 1000;
pub const linger_ms_default = 250;
pub const actions_max = 67108864;
pub const drain_rounds_max = 4096;
pub const relay_rounds_max = 4096;
pub const relay_receive_ms = 25;
pub const relay_datagram_bytes = 2048;
pub const Role = enum { seed, download };
pub const Phase = enum { idle, announced, connected, finished, canceled };
pub const Drained = enum { idle, peer_closed };
pub const Stream = peer_module.Stream;
pub const Endpoint = signaling.Endpoint;
pub const Counters = signaling.Counters;
pub const Impairment = peer_module.Impairment;
pub const Statistics = peer_module.Statistics;

pub const Workspace = struct {
    tracker: signaling.Workspace,
    peer: peer_module.Workspace,
    relay_input: [relay_datagram_bytes]u8,
    relay_output: [relay_datagram_bytes]u8,
};

pub const TurnServer = struct {
    address: Io.net.IpAddress,
    credentials: turn.wire.Credentials,
};

pub const Identity = struct {
    key: [16]u8,

    pub fn peer_id(self: Identity, io: Io, info_hash: [20]u8) [20]u8 {
        var result: [20]u8 = undefined;
        @memcpy(result[0..8], "-ZT0001-");
        io.random(result[8..14]);
        result[14..20].* = self.tag(info_hash, result[8..14].*);
        return result;
    }

    pub fn owns(self: Identity, info_hash: [20]u8, candidate: [20]u8) bool {
        const expected = self.tag(info_hash, candidate[8..14].*);
        return std.mem.eql(u8, &expected, candidate[14..20]);
    }

    fn tag(self: Identity, info_hash: [20]u8, nonce: [6]u8) [6]u8 {
        var digest: [8]u8 = undefined;
        const message = info_hash ++ nonce;
        std.crypto.auth.siphash.SipHash64(2, 4).create(&digest, &message, &self.key);
        return digest[0..6].*;
    }
};

pub const Options = struct {
    trackers: []const Endpoint,
    roots: chain.Certificates = .{ .bytes = &.{}, .spans = &.{} },
    info_hash: [20]u8,
    peer_id: [20]u8,
    role: Role,
    left_bytes: u64 = 0,
    bind: Io.net.IpAddress,
    stun_server: ?Io.net.IpAddress = null,
    turn_servers: []const TurnServer = &.{},
    finish: Io.Timeout,
    impairment: Impairment = .{},
    identity: ?Identity = null,
    depart_on_answer: bool = false,
    tracker_connect_ms: u32 = peer_module.timeout_ms_max,
    answer_ms: u32 = peer_module.timeout_ms_max,
    establish_ms: u32 = peer_module.timeout_ms_max,
};

pub const Discovery = struct {
    io: Io,
    workspace: *Workspace,
    role: Role,
    peer_id: [20]u8,
    socket: Io.net.Socket = undefined,
    socket_open: bool = false,
    tracker: signaling.Signaling = undefined,
    tracker_open: bool = false,
    tracker_index: u8 = 0,
    tracker_failure: ?anyerror = null,
    reflexive: ?Io.net.IpAddress = null,
    gather_failure: ?anyerror = null,
    turn_client: turn.Client = undefined,
    turn_open: bool = false,
    relay: ?peer_module.RelayCandidate = null,
    relay_failure: ?anyerror = null,
    peer: peer_module.Peer = undefined,
    peer_open: bool = false,
    entropy: peer_module.Entropy = undefined,
    remote_peer_id: [20]u8 = @splat(0),
    finish_timeout: Io.Timeout = .none,
    identity: ?Identity = null,
    depart_on_answer: bool = false,
    info_hash: [20]u8 = @splat(0),
    answer_ms: u32 = peer_module.timeout_ms_max,
    phase: Phase = .idle,

    pub fn start(self: *Discovery, io: Io, workspace: *Workspace, options: Options) !void {
        if (options.trackers.len == 0) return error.RtcTrackerRequired;
        if (options.trackers.len > trackers_max) return error.RtcTrackersFull;
        _ = try peer_module.remaining_ms(io, options.finish);
        self.* = .{
            .io = io,
            .workspace = workspace,
            .role = options.role,
            .peer_id = options.peer_id,
            .finish_timeout = options.finish,
            .identity = options.identity,
            .depart_on_answer = options.depart_on_answer,
            .info_hash = options.info_hash,
            .answer_ms = options.answer_ms,
        };
        errdefer self.cancel();
        io.random(std.mem.asBytes(&self.entropy));
        self.socket = try options.bind.bind(io, .{ .mode = .dgram, .protocol = .udp });
        self.socket_open = true;
        if (options.stun_server) |server| self.gather(server);
        self.allocate_relay(options.turn_servers);
        try self.peer.init(io, &workspace.peer, .{
            .socket = self.socket,
            .finish = options.finish,
            .entropy = &self.entropy,
            .reflexive = self.reflexive,
            .relay = self.relay,
            .impairment = options.impairment,
            .establish_ms = options.establish_ms,
        });
        self.peer_open = true;
        try self.connect_tracker(options);
        try self.announce(options);
        self.phase = .announced;
    }

    pub fn connect(self: *Discovery) !*Stream {
        if (self.phase != .announced) return error.RtcDiscoveryNotAnnounced;
        errdefer self.cancel();
        switch (self.role) {
            .seed => {
                const offer = try self.wait_foreign_offer();
                try self.admit_remote(offer.remote_peer_id);
                const answer = try self.peer.answer(offer.sdp);
                try self.tracker.answer(answer);
                if (self.depart_on_answer) try self.tracker.depart();
            },
            .download => {
                const limit = self.finish_timeout;
                self.tracker.deadline = try peer_module.earlier(self.io, limit, self.answer_ms);
                const answer = try self.tracker.wait_answer();
                self.tracker.deadline = limit;
                try self.admit_remote(answer.remote_peer_id);
                try self.peer.accept_answer(answer.sdp);
            },
        }
        const stream = try self.peer.establish();
        self.phase = .connected;
        return stream;
    }

    fn wait_foreign_offer(self: *Discovery) !signaling.Offer {
        while (true) {
            const offer = try self.tracker.wait_offer();
            if (!self.owns(offer.remote_peer_id)) return offer;
            try self.tracker.decline();
        }
    }

    fn owns(self: *const Discovery, remote_peer_id: [20]u8) bool {
        const identity = self.identity orelse return false;
        return identity.owns(self.info_hash, remote_peer_id);
    }

    pub fn leave_tracker(self: *Discovery) void {
        if (self.phase != .connected or !self.tracker_open) return;
        self.tracker_open = false;
        defer self.tracker.cancel();
        self.tracker.deadline = peer_module.earlier(
            self.io,
            self.finish_timeout,
            leave_timeout_ms,
        ) catch return;
        self.tracker.depart() catch |err| self.restore_cancel(err);
    }

    pub fn drain(self: *Discovery, linger_ms: u32) !Drained {
        if (self.phase != .connected) return error.RtcDiscoveryNotConnected;
        const stream = &self.peer.stream;
        const start_ms = now_ms(self.io);
        for (0..drain_rounds_max) |_| {
            const sender = self.peer.connection.sender orelse return .idle;
            if (sender.available() and now_ms(self.io) - start_ms >= linger_ms) return .idle;
            stream.driver.progress(stream.driver.context, stream.timeout) catch |err| {
                if (err == error.RtcClosed) return .peer_closed;
                return err;
            };
            if (stream.loan) |loan| {
                stream.loan = null;
                stream.offset = 0;
                try self.peer.connection.release(loan.token);
            }
            const loan = self.peer.connection.next_message() catch |err| {
                if (err == error.RtcClosed) return .peer_closed;
                return err;
            } orelse continue;
            try self.peer.connection.release(loan.token);
        }
        return error.RtcDrainBudget;
    }

    pub fn finish(self: *Discovery, counters: Counters) !void {
        if (self.phase != .connected) return error.RtcDiscoveryNotConnected;
        errdefer self.cancel();
        self.peer.close();
        self.peer_open = false;
        try self.tracker.stop(counters);
        self.tracker_open = false;
        self.release();
        self.phase = .finished;
    }

    pub fn statistics(self: *const Discovery) Statistics {
        if (!self.peer_open) return .{};
        return self.peer.statistics();
    }

    pub fn close(self: *Discovery) void {
        if (self.phase == .connected and self.peer_open) self.peer.close();
        self.peer_open = false;
        self.cancel();
    }

    pub fn cancel(self: *Discovery) void {
        if (self.phase == .canceled or self.phase == .finished) return;
        if (self.peer_open) self.peer.cancel();
        self.peer_open = false;
        if (self.tracker_open) self.tracker.cancel();
        self.tracker_open = false;
        self.release();
        self.phase = .canceled;
    }

    fn release(self: *Discovery) void {
        self.release_relay();
        if (self.socket_open) self.socket.close(self.io);
        self.socket_open = false;
        std.crypto.secureZero(u8, std.mem.asBytes(&self.entropy));
    }

    fn gather(self: *Discovery, server: Io.net.IpAddress) void {
        const remaining = peer_module.remaining_ms(self.io, self.finish_timeout) catch |err| {
            self.gather_failure = err;
            return;
        };
        const result = socket_gather.collect(self.io, self.socket, .{
            .server = server,
            .now_ms = now_ms(self.io),
            .timeout_ms = @min(remaining / 4, gather_timeout_ms_max),
        }) catch |err| {
            self.restore_cancel(err);
            self.gather_failure = err;
            return;
        };
        self.reflexive = result.candidate.address;
    }

    fn allocate_relay(self: *Discovery, servers: []const TurnServer) void {
        for (servers) |server| {
            if (!same_family(server.address, self.socket.address)) continue;
            self.allocate_one(server) catch |err| {
                self.restore_cancel(err);
                if (err == error.Canceled) return;
                if (self.turn_open) self.turn_client.abort();
                self.turn_open = false;
                self.relay_failure = err;
                continue;
            };
            return;
        }
    }

    fn allocate_one(self: *Discovery, server: TurnServer) !void {
        const remaining = try peer_module.remaining_ms(self.io, self.finish_timeout);
        var seed: [32]u8 = undefined;
        self.io.random(&seed);
        self.turn_client = try turn.Client.init(.{
            .server = server.address,
            .family = if (self.socket.address == .ip6) .ip6 else .ip4,
            .credentials = server.credentials,
            .seed = seed,
            .now_ms = now_ms(self.io),
            .connect_timeout_ms = @max(1, @min(remaining / 4, gather_timeout_ms_max)),
        });
        self.turn_open = true;
        const client = &self.turn_client;
        for (0..relay_rounds_max) |_| {
            try self.send_relay_control();
            if (client.state == .active) {
                const allocation = client.allocation orelse return error.TurnNotAllocated;
                self.relay = .{
                    .client = client,
                    .relayed = allocation.relayed,
                    .mapped = allocation.mapped,
                };
                return;
            }
            try self.receive_relay_control();
        }
        return error.TurnTimeout;
    }

    fn send_relay_control(self: *Discovery) !void {
        const now = now_ms(self.io);
        const output = &self.workspace.relay_output;
        const datagram = try self.turn_client.poll(now, output) orelse return;
        try self.socket.sendTimeout(self.io, &datagram.destination, datagram.bytes, .{
            .duration = .{ .clock = .awake, .raw = .fromMilliseconds(relay_receive_ms) },
        });
    }

    fn receive_relay_control(self: *Discovery) !void {
        const packet = self.socket.receiveTimeout(self.io, &self.workspace.relay_input, .{
            .duration = .{ .clock = .awake, .raw = .fromMilliseconds(relay_receive_ms) },
        }) catch |err| {
            if (err == error.Timeout) return;
            return err;
        };
        if (packet.flags.trunc) return;
        _ = self.turn_client.receive(.{
            .source = packet.from,
            .bytes = packet.data,
            .now_ms = now_ms(self.io),
        }) catch |err| {
            if (self.turn_client.failure != null) return err;
            return;
        };
    }

    fn release_relay(self: *Discovery) void {
        if (!self.turn_open) return;
        self.turn_open = false;
        self.relay = null;
        defer self.turn_client.abort();
        if (!self.socket_open) return;
        self.turn_client.close(now_ms(self.io)) catch return;
        self.send_relay_control() catch |err| self.restore_cancel(err);
    }

    fn restore_cancel(self: *const Discovery, err: anyerror) void {
        if (err == error.Canceled) self.io.recancel();
    }

    fn connect_tracker(self: *Discovery, options: Options) !void {
        var offer_id: [20]u8 = undefined;
        self.io.random(&offer_id);
        for (options.trackers, 0..) |endpoint, index| {
            self.tracker = signaling.Signaling.connect(self.io, .{
                .endpoint = endpoint,
                .identity = .{
                    .info_hash = options.info_hash,
                    .peer_id = options.peer_id,
                    .offer_id = offer_id,
                },
                .deadline = try peer_module.earlier(
                    self.io,
                    options.finish,
                    options.tracker_connect_ms,
                ),
                .roots = options.roots,
            }, &self.workspace.tracker) catch |err| {
                if (err == error.Canceled) return err;
                self.tracker_failure = err;
                continue;
            };
            self.tracker.deadline = options.finish;
            self.tracker_open = true;
            self.tracker_index = @intCast(index);
            return;
        }
        return self.tracker_failure orelse error.RtcTrackerUnavailable;
    }

    fn announce(self: *Discovery, options: Options) !void {
        switch (options.role) {
            .seed => try self.tracker.start_seed(),
            .download => {
                const offer = try self.peer.offer();
                try self.tracker.start_offer(offer, options.left_bytes);
            },
        }
    }

    fn admit_remote(self: *Discovery, remote_peer_id: [20]u8) !void {
        if (std.mem.eql(u8, &remote_peer_id, &self.peer_id) or self.owns(remote_peer_id))
            return error.RtcSelfPeer;
        self.remote_peer_id = remote_peer_id;
    }
};

pub fn serve_seed(
    session: *browser_seed.Session,
    stream: *Stream,
    content: []const u8,
    expected_peer_id: [20]u8,
) !void {
    try begin_seed(session, stream, expected_peer_id);
    var input: [browser_seed.input_bytes_max]u8 = undefined;
    var length: usize = 0;
    var offset: usize = 0;
    for (0..actions_max) |_| {
        if (session.uploaded_bytes == session.total_bytes and session.action() != .output)
            return;
        switch (session.action()) {
            .read => try supply_seed(session, content, now_ms(stream.io)),
            .output => {
                try stream.write_all(session.output());
                try session.ack_output(true, now_ms(stream.io));
            },
            .need_input => {
                if (offset == length) {
                    length = try stream.read_some(&input);
                    offset = 0;
                    if (length == 0) return error.UnexpectedEof;
                }
                try session.feed(input[offset..length], now_ms(stream.io));
                offset += session.consumed_bytes;
            },
            .fail => return session.failure orelse error.SeedFailed,
            .ready, .closed => return error.SeedClosed,
        }
    }
    return error.RtcActionBudget;
}

pub fn supply_seed(session: *browser_seed.Session, content: []const u8, now: u64) !void {
    const destination = session.read_destination();
    const offset = session.read_offset();
    if (offset > content.len or destination.len > content.len - offset)
        return error.SourceRangeInvalid;
    @memcpy(destination, content[@intCast(offset)..][0..destination.len]);
    try session.ack_read(true, now);
}

fn begin_seed(
    session: *browser_seed.Session,
    stream: *Stream,
    expected_peer_id: [20]u8,
) !void {
    try session.begin_peer(now_ms(stream.io));
    if (session.action() != .output) return error.RtcHandshakeOutputMissing;
    try stream.write_all(session.output());
    try session.ack_output(true, now_ms(stream.io));
    var header: [handshake.handshake_bytes_len]u8 = undefined;
    try stream.read_all(&header);
    _ = try handshake.decode_handshake(&header, .{
        .info_hash = session.torrent.info_hash,
        .peer_id = expected_peer_id,
    });
    try session.feed(&header, now_ms(stream.io));
    if (session.consumed_bytes != header.len) return error.RtcHandshakeNotConsumed;
}

pub fn download(
    session: *browser_download.Session,
    stream: *Stream,
    output: []u8,
    expected_peer_id: [20]u8,
) !void {
    if (output.len < session.total_bytes) return error.BufferTooSmall;
    var input: [browser_download.input_bytes_max]u8 = undefined;
    var length: usize = 0;
    var offset: usize = 0;
    var greeted = false;
    for (0..actions_max) |_| {
        const now = now_ms(stream.io);
        switch (session.action()) {
            .output => {
                try stream.write_all(session.output());
                try session.ack_output(true, now);
            },
            .store => {
                try store_piece(session, output);
                try session.ack_store(true, now);
            },
            .flush => try session.ack_flush(true, now),
            .complete => return,
            .need_input => {
                if (!greeted) {
                    try greet_download(session, stream, expected_peer_id);
                    greeted = true;
                    continue;
                }
                if (offset == length) {
                    length = try stream.read_some(&input);
                    offset = 0;
                    if (length == 0) return error.UnexpectedEof;
                }
                try session.feed(input[offset..length], now);
                offset += session.consumed_bytes;
            },
            .fail => return session.failure orelse error.DownloadFailed,
            .metadata_ready, .read_existing => return error.RtcDownloadActionUnsupported,
        }
    }
    return error.RtcActionBudget;
}

fn greet_download(
    session: *browser_download.Session,
    stream: *Stream,
    expected_peer_id: [20]u8,
) !void {
    var header: [handshake.handshake_bytes_len]u8 = undefined;
    try stream.read_all(&header);
    _ = try handshake.decode_handshake(&header, .{
        .info_hash = session.info_hash,
        .peer_id = expected_peer_id,
    });
    try session.feed(&header, now_ms(stream.io));
    if (session.consumed_bytes != header.len) return error.RtcHandshakeNotConsumed;
}

fn store_piece(session: *browser_download.Session, output: []u8) !void {
    const bytes = session.stored_piece();
    const offset = session.piece_offset();
    if (bytes.len == 0) return error.RtcStoreEmpty;
    if (offset > output.len or bytes.len > output.len - offset) return error.RtcStoreRange;
    @memcpy(output[@intCast(offset)..][0..bytes.len], bytes);
}

fn same_family(first: Io.net.IpAddress, second: Io.net.IpAddress) bool {
    return std.meta.activeTag(first) == std.meta.activeTag(second);
}

fn now_ms(io: Io) u64 {
    return @intCast(@max(0, Io.Clock.awake.now(io).toMilliseconds()));
}
