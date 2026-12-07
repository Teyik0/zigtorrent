const std = @import("std");
const rtc = @import("connection.zig");
const sdp = @import("sdp.zig");
const stream_module = @import("stream.zig");
const socket_driver = @import("socket_driver.zig");
const identity_module = @import("../dtls/identity.zig");
const credentials = @import("../ice/credentials.zig");
const ice = @import("../ice/types.zig");
const sctp = @import("../sctp/root.zig");
const turn = @import("../turn/client.zig");
const Io = std.Io;

pub const Role = enum { offerer, answerer };
pub const Phase = enum { idle, offered, negotiated, open, closed };
pub const Entropy = [9][32]u8;
pub const timeout_ms_max = 60000;
pub const sctp_rto_ms = 1000;
pub const sctp_port = 5000;
pub const establish_rounds_max = 65536;
pub const close_timeout_ms = 1000;
const close_timeout: Io.Timeout = .{
    .duration = .{ .clock = .awake, .raw = .fromMilliseconds(close_timeout_ms) },
};
pub const Stream = stream_module.Stream;
pub const Impairment = socket_driver.Impairment;
pub const relay_priority = 16777215;
pub const relay_foundation = 3;

pub const RelayCandidate = struct {
    client: *turn.Client,
    relayed: Io.net.IpAddress,
    mapped: Io.net.IpAddress,
};

pub const Workspace = struct {
    connection: rtc.Workspace,
    local: [sdp.bytes_max]u8,
    remote: [sdp.bytes_max]u8,
};

pub const Options = struct {
    socket: Io.net.Socket,
    finish: Io.Timeout,
    entropy: *const Entropy,
    reflexive: ?Io.net.IpAddress = null,
    relay: ?RelayCandidate = null,
    impairment: Impairment = .{},
    establish_ms: u32 = timeout_ms_max,
};

const Link = struct {
    driver: socket_driver.Driver,
    finish: Io.Timeout,

    fn interface(self: *Link) stream_module.Driver {
        return .{ .context = self, .progress = progress };
    }

    fn progress(context: *anyopaque, timeout: Io.Timeout) !void {
        const self: *Link = @ptrCast(@alignCast(context));
        if (timeout != .deadline) return error.RtcDeadlineRequired;
        if (timeout.deadline.clock != .awake) return error.RtcClockUnsupported;
        if (timeout.deadline.raw.nanoseconds > self.finish.deadline.raw.nanoseconds)
            return error.RtcDeadlineExtended;
        const remaining = try remaining_ms(self.driver.io, self.finish);
        if (self.driver.connection.association == null)
            self.driver.connection.options.association.timeout_ms = remaining;
        try self.driver.advance(timeout);
    }
};

pub const Peer = struct {
    io: Io,
    workspace: *Workspace,
    options: Options,
    identity: identity_module.Identity,
    local: sdp.Description = undefined,
    remote: sdp.Description = undefined,
    connection: rtc.Connection = undefined,
    link: Link = undefined,
    stream: Stream = undefined,
    role: Role = .offerer,
    phase: Phase = .idle,

    pub fn init(self: *Peer, io: Io, workspace: *Workspace, options: Options) !void {
        _ = try remaining_ms(io, options.finish);
        if (options.socket.address.getPort() == 0) return error.RtcSocketUnbound;
        if (options.reflexive) |address| {
            if (!same_family(address, options.socket.address)) return error.RtcReflexiveFamily;
        }
        if (options.relay) |relay| {
            if (!same_family(relay.relayed, options.socket.address)) return error.RtcRelayFamily;
        }
        self.* = .{
            .io = io,
            .workspace = workspace,
            .options = options,
            .identity = try identity_module.Identity.init(.{
                .private_seed = options.entropy[0],
                .now_sec = @intCast(@max(0, Io.Clock.real.now(io).toSeconds())),
            }),
        };
    }

    pub fn offer(self: *Peer) ![]const u8 {
        if (self.phase != .idle) return error.RtcPeerStarted;
        errdefer self.cancel();
        const source = try self.encode_local(.offer, .actpass, "0");
        self.local = try sdp.parse(source, .offer);
        self.role = .offerer;
        self.phase = .offered;
        return source;
    }

    pub fn accept_answer(self: *Peer, answer_source: []const u8) !void {
        if (self.phase != .offered) return error.RtcPeerNotOffered;
        errdefer self.cancel();
        self.remote = try sdp.parse(try self.keep_remote(answer_source), .answer);
        try self.negotiate(true);
    }

    pub fn answer(self: *Peer, offer_source: []const u8) ![]const u8 {
        if (self.phase != .idle) return error.RtcPeerStarted;
        errdefer self.cancel();
        self.remote = try sdp.parse(try self.keep_remote(offer_source), .offer);
        const mid = self.remote.mid.bytes(self.remote.source);
        const source = try self.encode_local(.answer, .active, mid);
        self.local = try sdp.parse(source, .answer);
        self.role = .answerer;
        try self.negotiate(false);
        return source;
    }

    pub fn establish(self: *Peer) !*Stream {
        if (self.phase != .negotiated) return error.RtcPeerNotNegotiated;
        errdefer self.cancel();
        const finish = try earlier(self.io, self.options.finish, self.options.establish_ms);
        for (0..establish_rounds_max) |_| {
            if (self.connection.opened()) {
                self.phase = .open;
                return &self.stream;
            }
            try Link.progress(&self.link, finish);
            if (self.stream.loan == null) self.stream.loan = try self.connection.next_message();
        }
        return error.RtcEstablishBudget;
    }

    pub fn statistics(self: *const Peer) Statistics {
        if (self.phase != .negotiated and self.phase != .open) return .{};
        const driver = &self.link.driver;
        return .{
            .sent = driver.sent,
            .received = driver.received,
            .dropped = driver.dropped,
            .reordered = driver.reordered,
            .ignored = driver.ignored,
            .retransmitted = if (self.connection.sender) |sender| sender.retransmitted else 0,
            .relayed_sent = driver.relayed_sent,
            .relayed_received = driver.relayed_received,
            .relay_selected = driver.relay_selected(),
        };
    }

    pub fn close(self: *Peer) void {
        if (self.phase == .open and self.connection.failure == null) {
            self.link.driver.send_close(close_timeout) catch |err| {
                if (err == error.Canceled) self.io.recancel();
            };
        }
        self.cancel();
    }

    pub fn cancel(self: *Peer) void {
        if (self.phase == .closed) return;
        if (self.phase == .negotiated or self.phase == .open) self.stream.cancel();
        if (self.phase != .idle) {
            std.crypto.secureZero(u8, std.mem.asBytes(&self.local.credentials));
            std.crypto.secureZero(u8, std.mem.asBytes(&self.remote.credentials));
        }
        self.identity.clear();
        std.crypto.secureZero(u8, &self.workspace.local);
        std.crypto.secureZero(u8, &self.workspace.remote);
        self.phase = .closed;
    }

    fn keep_remote(self: *Peer, source: []const u8) ![]const u8 {
        if (source.len > self.workspace.remote.len) return error.SdpTooLarge;
        if (overlap(source, std.mem.asBytes(self.workspace))) return error.RtcAliasedBuffer;
        const kept = self.workspace.remote[0..source.len];
        @memcpy(kept, source);
        return kept;
    }

    fn encode_local(self: *Peer, kind: sdp.Kind, setup: sdp.Setup, mid: []const u8) ![]const u8 {
        const entropy = self.options.entropy;
        var fragment: [8]u8 = undefined;
        var secret: [64]u8 = undefined;
        defer std.crypto.secureZero(u8, &secret);
        var locals: [3]sdp.LocalCandidate = undefined;
        const count = self.local_candidates(&locals);
        return sdp.encode(.{
            .kind = kind,
            .setup = setup,
            .credentials = try credentials.Credentials.init(.{
                .ufrag = try std.fmt.bufPrint(&fragment, "{x}", .{entropy[1][0..4]}),
                .password = try std.fmt.bufPrint(&secret, "{x}", .{entropy[1][4..32]}),
            }),
            .fingerprint = self.identity.fingerprint,
            .mid = mid,
            .candidates = locals[0..count],
            .session_id = std.mem.readInt(u32, entropy[3][12..16], .big),
            .sctp_port = sctp_port,
        }, &self.workspace.local);
    }

    fn local_candidates(self: *const Peer, locals: *[3]sdp.LocalCandidate) usize {
        const host = self.options.socket.address;
        locals[0] = .{ .candidate = .{ .address = host } };
        var count: usize = 1;
        if (self.options.reflexive) |mapped| {
            if (!mapped.eql(&host)) {
                locals[count] = .{ .related = host, .candidate = .{
                    .address = mapped,
                    .kind = .server_reflexive,
                    .foundation = 2,
                    .priority = 1694498815,
                } };
                count += 1;
            }
        }
        if (self.options.relay) |relay| {
            locals[count] = .{ .related = relay.mapped, .candidate = .{
                .address = relay.relayed,
                .kind = .relay,
                .foundation = relay_foundation,
                .priority = relay_priority,
            } };
            count += 1;
        }
        return count;
    }

    fn attach_relay(self: *Peer) void {
        const relay = self.options.relay orelse return;
        const agent = &self.connection.transport.ice;
        const socket = for (agent.locals[0..agent.local_count], 0..) |local, index| {
            if (local.kind == .relay) break @as(u8, @intCast(index));
        } else return;
        for (agent.remotes[0..agent.remote_count]) |remote| {
            if (!same_family(remote.address, relay.relayed)) continue;
            _ = relay.client.allow_peer(remote.address) catch continue;
        }
        self.link.driver.relay = .{ .client = relay.client, .socket = socket };
    }

    fn negotiate(self: *Peer, local_offer: bool) !void {
        const now = now_ms(self.io);
        const remaining = try remaining_ms(self.io, self.options.finish);
        const answer_setup = if (local_offer) self.remote.setup else self.local.setup;
        const answerer_client = answer_setup == .active;
        const local_client = if (local_offer) !answerer_client else answerer_client;
        self.connection = try rtc.Connection.init_sdp(
            &self.workspace.connection,
            connection_options(self, .{
                .now_ms = now,
                .remaining_ms = remaining,
                .client = local_client,
                .open_channel = local_offer,
            }),
            .{ .local = &self.local, .remote = &self.remote, .local_offer = local_offer },
        );
        self.link = .{
            .driver = .{
                .io = self.io,
                .socket = self.options.socket,
                .connection = &self.connection,
                .impairment = self.options.impairment,
            },
            .finish = self.options.finish,
        };
        self.attach_relay();
        self.stream = .{
            .connection = &self.connection,
            .io = self.io,
            .driver = self.link.interface(),
            .timeout = .none,
        };
        try self.stream.set_timeout(self.options.finish);
        self.phase = .negotiated;
    }
};

pub const Statistics = struct {
    sent: u32 = 0,
    received: u32 = 0,
    dropped: u32 = 0,
    reordered: u32 = 0,
    ignored: u32 = 0,
    retransmitted: u64 = 0,
    relayed_sent: u32 = 0,
    relayed_received: u32 = 0,
    relay_selected: bool = false,
};

const Negotiated = struct {
    now_ms: u64,
    remaining_ms: u32,
    client: bool,
    open_channel: bool,
};

fn connection_options(peer: *Peer, negotiated: Negotiated) rtc.Options {
    const entropy = peer.options.entropy;
    const tag = std.mem.readInt(u32, entropy[3][8..12], .big);
    return .{
        .transport = .{
            .ice = .{
                .local = peer.local.credentials,
                .remote = peer.remote.credentials,
                .seed = entropy[2],
                .tiebreaker = std.mem.readInt(u64, entropy[3][0..8], .big),
                .role = .controlled,
                .now_ms = negotiated.now_ms,
                .connect_timeout_ms = negotiated.remaining_ms,
            },
            .dtls = .{
                .identity = &peer.identity,
                .trusted_peer = peer.remote.fingerprint,
                .random = entropy[4],
                .ephemeral_seed = entropy[5],
                .now_ms = negotiated.now_ms,
                .timeout_ms = negotiated.remaining_ms,
            },
            .server_cookie_key = entropy[6],
        },
        .association = .{
            .authentication = .{ .key = entropy[7], .binding = entropy[8] },
            .local_port = sctp_port,
            .remote_port = sctp_port,
            .local_tag = if (tag == 0) 1 else tag,
            .initial_tsn = std.mem.readInt(u32, entropy[3][16..20], .big),
            .receiver_window_bytes = sctp.receive.window_bytes,
            .now_ms = negotiated.now_ms,
            .role = if (negotiated.client) .initiator else .responder,
            .timeout_ms = negotiated.remaining_ms,
            .rto_ms = sctp_rto_ms,
        },
        .open_channel = negotiated.open_channel,
    };
}

pub fn earlier(io: Io, finish: Io.Timeout, limit_ms: u32) !Io.Timeout {
    const remaining = try remaining_ms(io, finish);
    if (remaining <= limit_ms) return finish;
    return .{ .deadline = .{
        .clock = .awake,
        .raw = Io.Clock.awake.now(io).addDuration(.fromMilliseconds(limit_ms)),
    } };
}

pub fn remaining_ms(io: Io, timeout: Io.Timeout) !u32 {
    if (timeout != .deadline) return error.RtcDeadlineRequired;
    const end = timeout.deadline;
    if (end.clock != .awake) return error.RtcClockUnsupported;
    const remaining = std.math.sub(
        i96,
        end.raw.nanoseconds,
        Io.Clock.awake.now(io).nanoseconds,
    ) catch return error.InvalidDeadline;
    if (remaining < std.time.ns_per_ms) return error.Timeout;
    if (remaining > timeout_ms_max * std.time.ns_per_ms) return error.InvalidTimeout;
    return @intCast(@divFloor(remaining, std.time.ns_per_ms));
}

fn now_ms(io: Io) u64 {
    return @intCast(@max(0, Io.Clock.awake.now(io).toMilliseconds()));
}

fn same_family(first: Io.net.IpAddress, second: Io.net.IpAddress) bool {
    return std.meta.activeTag(first) == std.meta.activeTag(second);
}

fn overlap(a: []const u8, b: []const u8) bool {
    if (a.len == 0 or b.len == 0) return false;
    const x = @intFromPtr(a.ptr);
    const y = @intFromPtr(b.ptr);
    return if (x >= y) x - y < b.len else y - x < a.len;
}
