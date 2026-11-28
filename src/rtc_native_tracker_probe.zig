const std = @import("std");
const signaling = @import("net/webrtc/native_signaling.zig");
const rtc = @import("net/webrtc/connection.zig");
const stream_module = @import("net/webrtc/stream.zig");
const socket_driver = @import("net/webrtc/socket_driver.zig");
const sdp = @import("net/webrtc/sdp.zig");
const identity_module = @import("net/dtls/identity.zig");
const credentials = @import("net/ice/credentials.zig");
const sctp = @import("net/sctp/root.zig");
const seed = @import("session/browser_seed.zig");
const handshake = @import("peer/handshake.zig");
const chain = @import("crypto/chain.zig");
const runtime_module = @import("io/runtime.zig");
const Io = std.Io;

const Resources = struct {
    peer: *rtc.Workspace,
    tracker: *signaling.Workspace,
    seed: *seed.Workspace,
    content: []const u8,
};

const ConnectionOptions = struct {
    identity: *const identity_module.Identity,
    offer: *const sdp.Description,
    answer: *const sdp.Description,
    entropy: *const [6][32]u8,
    finish: Io.Timeout,
};

const PeerIo = struct {
    driver: socket_driver.Driver,
    finish: Io.Timeout,

    fn interface(self: *PeerIo) stream_module.Driver {
        return .{ .context = self, .progress = progress };
    }

    fn progress(context: *anyopaque, timeout: Io.Timeout) !void {
        const self: *PeerIo = @ptrCast(@alignCast(context));
        if (timeout != .deadline) return error.RtcDeadlineRequired;
        if (timeout.deadline.clock != .awake) return error.RtcClockUnsupported;
        if (timeout.deadline.raw.nanoseconds > self.finish.deadline.raw.nanoseconds)
            return error.RtcDeadlineExtended;
        const remaining = try signaling.remaining_ms(self.driver.io, self.finish);
        if (self.driver.connection.association == null)
            self.driver.connection.options.association.timeout_ms = remaining;
        try self.driver.advance(timeout);
    }
};

pub fn main(init: std.process.Init) u8 {
    execute(init) catch |err| {
        var buffer: [256]u8 = undefined;
        var writer = Io.File.stderr().writer(init.io, &buffer);
        writer.interface.print("error: {s}\n", .{@errorName(err)}) catch return 1;
        writer.interface.flush() catch return 1;
        return 1;
    };
    return 0;
}

fn execute(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 7 and args.len != 8) return error.InvalidArguments;
    var peer_id: [20]u8 = undefined;
    if ((try std.fmt.hexToBytes(&peer_id, args[6])).len != 20) return error.InvalidPeerId;
    var runtime: runtime_module.Runtime = undefined;
    try runtime.init();
    defer runtime.deinit();
    const io = runtime.io();
    const finish: Io.Timeout = .{ .deadline = .{
        .clock = .awake,
        .raw = Io.Clock.awake.now(io).addDuration(.fromSeconds(30)),
    } };
    const resources = try allocate(init, args);
    var session: seed.Session = .{};
    defer session.cancel();
    try session.init(resources.seed, try load(io, args[4], &resources.seed.source), .{
        .peer_id = peer_id,
        .now_ms = now_ms(io),
        .deadline_ms = @intCast(finish.deadline.raw.toMilliseconds()),
    });
    if (session.total_bytes != resources.content.len) return error.SourceLengthMismatch;
    try verify_source(&session, resources.content, io, finish);
    var entropy: [6][32]u8 = undefined;
    io.random(std.mem.asBytes(&entropy));
    defer std.crypto.secureZero(u8, std.mem.asBytes(&entropy));
    var root: [chain.certificate_bytes_max]u8 = undefined;
    const trust = if (args.len == 8) try load(io, args[7], &root) else &.{};
    const spans: [1]chain.Span = .{.{ .start = 0, .end = @intCast(trust.len) }};
    var tracker = try signaling.Signaling.connect(io, .{
        .endpoint = .{
            .url = args[1],
            .address = try Io.net.IpAddress.parseLiteral(args[2]),
            .provenance = .configured,
            .routing = .direct_public,
            .scope = .public_v1,
        },
        .identity = .{
            .info_hash = session.torrent.info_hash,
            .peer_id = peer_id,
            .offer_id = entropy[5][0..20].*,
        },
        .deadline = finish,
        .roots = .{ .bytes = trust, .spans = if (trust.len == 0) &.{} else &spans },
    }, resources.tracker);
    defer tracker.cancel();
    try tracker.start_seed();
    try report(io, "ready", &session);
    try transfer(io, args[3], resources, &session, &tracker, &entropy);
    try tracker.stop(.{ .left_bytes = 0, .uploaded_bytes = session.uploaded_bytes });
    try report(io, "sent", &session);
}

fn allocate(init: std.process.Init, args: []const [:0]const u8) !Resources {
    const allocator = init.arena.allocator();
    const content = try allocator.alloc(u8, 8 * 1024 * 1024);
    return .{
        .peer = try allocator.create(rtc.Workspace),
        .tracker = try allocator.create(signaling.Workspace),
        .seed = try allocator.create(seed.Workspace),
        .content = try load(init.io, args[5], content),
    };
}

fn transfer(
    io: Io,
    bind: []const u8,
    resources: Resources,
    session: *seed.Session,
    tracker: *signaling.Signaling,
    entropy: *const [6][32]u8,
) !void {
    const remote = try tracker.wait_offer();
    if (std.mem.eql(u8, &remote.remote_peer_id, &session.peer_id))
        return error.RtcSelfPeer;
    var offer = try sdp.parse(remote.sdp, .offer);
    defer std.crypto.secureZero(u8, std.mem.asBytes(&offer.credentials));
    const address = try Io.net.IpAddress.parseLiteral(bind);
    const socket = try address.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer socket.close(io);
    var identity = try identity_module.Identity.init(.{
        .private_seed = entropy[0],
        .now_sec = @intCast(Io.Clock.real.now(io).toSeconds()),
    });
    defer identity.clear();
    var answer = try make_answer(
        &offer,
        &identity,
        entropy[1],
        socket.address,
        &resources.tracker.answer,
    );
    defer std.crypto.secureZero(u8, std.mem.asBytes(&answer.credentials));
    var connection = try make_connection(io, resources.peer, .{
        .identity = &identity,
        .offer = &offer,
        .answer = &answer,
        .entropy = entropy,
        .finish = tracker.deadline,
    });
    defer connection.cancel();
    try tracker.answer(answer.source);
    var peer_io: PeerIo = .{
        .driver = .{ .io = io, .socket = socket, .connection = &connection },
        .finish = tracker.deadline,
    };
    var stream: stream_module.Stream = .{
        .connection = &connection,
        .io = io,
        .driver = peer_io.interface(),
        .timeout = .none,
    };
    try stream.set_timeout(tracker.deadline);
    try serve(session, &stream, resources.content, remote.remote_peer_id);
}

fn make_answer(
    offer: *const sdp.Description,
    identity: *const identity_module.Identity,
    entropy: [32]u8,
    address: Io.net.IpAddress,
    output: []u8,
) !sdp.Description {
    var fragment: [8]u8 = undefined;
    var secret: [64]u8 = undefined;
    defer std.crypto.secureZero(u8, &secret);
    const local: [1]sdp.LocalCandidate = .{.{ .candidate = .{ .address = address } }};
    return sdp.parse(try sdp.encode(.{
        .kind = .answer,
        .setup = .active,
        .credentials = try credentials.Credentials.init(.{
            .ufrag = try std.fmt.bufPrint(&fragment, "{x}", .{entropy[0..4]}),
            .password = try std.fmt.bufPrint(&secret, "{x}", .{&entropy}),
        }),
        .fingerprint = identity.fingerprint,
        .mid = offer.mid.bytes(offer.source),
        .candidates = &local,
        .session_id = 1,
    }, output), .answer);
}

fn make_connection(
    io: Io,
    space: *rtc.Workspace,
    options: ConnectionOptions,
) !rtc.Connection {
    const identity = options.identity;
    const offer = options.offer;
    const answer = options.answer;
    const entropy = options.entropy;
    const now = now_ms(io);
    const remaining = try signaling.remaining_ms(io, options.finish);
    const tag = std.mem.readInt(u32, entropy[2][0..4], .big);
    return rtc.Connection.init_sdp(space, .{
        .transport = .{
            .ice = .{
                .local = answer.credentials,
                .remote = offer.credentials,
                .seed = entropy[2],
                .tiebreaker = std.mem.readInt(u64, entropy[2][4..12], .big),
                .role = .controlled,
                .now_ms = now,
                .connect_timeout_ms = remaining,
            },
            .dtls = .{
                .identity = identity,
                .trusted_peer = offer.fingerprint,
                .random = entropy[3],
                .ephemeral_seed = entropy[4],
                .now_ms = now,
                .timeout_ms = remaining,
            },
        },
        .association = .{
            .authentication = .{ .key = entropy[2], .binding = entropy[3] },
            .local_port = 5000,
            .remote_port = offer.sctp_port,
            .local_tag = if (tag == 0) 1 else tag,
            .initial_tsn = std.mem.readInt(u32, entropy[4][0..4], .big),
            .receiver_window_bytes = sctp.receive.window_bytes,
            .now_ms = now,
            .role = .initiator,
            .timeout_ms = remaining,
        },
    }, .{ .local = answer, .remote = offer, .local_offer = false });
}

fn verify_source(
    session: *seed.Session,
    content: []const u8,
    io: Io,
    finish: Io.Timeout,
) !void {
    while (session.action() == .read) {
        _ = try signaling.remaining_ms(io, finish);
        try supply(session, content, io);
    }
    if (session.action() != .ready) return session.failure orelse error.SourceNotVerified;
}

fn supply(session: *seed.Session, content: []const u8, io: Io) !void {
    const destination = session.read_destination();
    const offset = session.read_offset();
    if (offset > content.len or destination.len > content.len - offset)
        return error.SourceRangeInvalid;
    @memcpy(destination, content[@intCast(offset)..][0..destination.len]);
    try session.ack_read(true, now_ms(io));
}

fn serve(
    session: *seed.Session,
    stream: *stream_module.Stream,
    content: []const u8,
    expected_peer_id: [20]u8,
) !void {
    while (!stream.connection.opened()) {
        try stream.driver.progress(stream.driver.context, stream.timeout);
        if (stream.loan == null) stream.loan = try stream.connection.next_message();
    }
    try begin_peer(session, stream, expected_peer_id);
    var input: [65536]u8 = undefined;
    var length: usize = 0;
    var offset: usize = 0;
    while (session.uploaded_bytes < session.total_bytes or session.action() == .output) {
        switch (session.action()) {
            .read => try supply(session, content, stream.io),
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
            else => return error.SeedClosed,
        }
    }
    while (!stream.connection.sender.?.available())
        try stream.driver.progress(stream.driver.context, stream.timeout);
}

fn begin_peer(
    session: *seed.Session,
    stream: *stream_module.Stream,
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

fn report(io: Io, event: []const u8, session: *const seed.Session) !void {
    var buffer: [512]u8 = undefined;
    var writer = Io.File.stdout().writer(io, &buffer);
    try writer.interface.print(
        "{{\"event\":\"{s}\",\"info_hash\":\"{x}\",\"peer_id\":\"{x}\"," ++
            "\"verified\":{d},\"uploaded\":{d}}}\n",
        .{
            event,
            &session.torrent.info_hash,
            &session.peer_id,
            session.verified_bytes,
            session.uploaded_bytes,
        },
    );
    try writer.interface.flush();
}

fn now_ms(io: Io) u64 {
    return @intCast(@max(0, Io.Clock.awake.now(io).toMilliseconds()));
}

fn load(io: Io, path: []const u8, output: []u8) ![]const u8 {
    const file = try Io.Dir.cwd().openFile(io, path, .{});
    defer file.close(io);
    var buffer: [1024]u8 = undefined;
    var reader = file.reader(io, &buffer);
    const length = try reader.interface.readSliceShort(output);
    _ = reader.interface.takeByte() catch |err| {
        if (err == error.EndOfStream) return output[0..length];
        return err;
    };
    return error.InputTooLarge;
}
