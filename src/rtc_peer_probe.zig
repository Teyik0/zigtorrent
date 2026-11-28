const std = @import("std");
const rtc = @import("net/webrtc/connection.zig");
const sdp = @import("net/webrtc/sdp.zig");
const dtls = @import("net/dtls/identity.zig");
const credentials = @import("net/ice/credentials.zig");
const socket_driver = @import("net/webrtc/socket_driver.zig");
const stream_module = @import("net/webrtc/stream.zig");
const seed = @import("session/browser_seed.zig");
const runtime_module = @import("io/runtime.zig");
const sctp = @import("net/sctp/root.zig");
const Io = std.Io;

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
    if (args.len != 6) return error.InvalidArguments;
    var peer_id: [20]u8 = undefined;
    if ((try std.fmt.hexToBytes(&peer_id, args[5])).len != 20) return error.InvalidPeerId;
    var runtime: runtime_module.Runtime = undefined;
    try runtime.init();
    defer runtime.deinit();
    const io = runtime.io();
    const address = try Io.net.IpAddress.parseLiteral(args[1]);
    const socket = try address.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer socket.close(io);
    const space = try init.arena.allocator().create(rtc.Workspace);
    const seed_space = try init.arena.allocator().create(seed.Workspace);
    const data = try init.arena.allocator().alloc(u8, 8 * 1024 * 1024);
    const content = try load(io, args[4], data);
    var offer_source: [sdp.bytes_max]u8 = undefined;
    var offer = try sdp.parse(try load(io, args[2], &offer_source), .offer);
    defer std.crypto.secureZero(u8, std.mem.asBytes(&offer.credentials));
    var seeds: [6][32]u8 = undefined;
    io.random(std.mem.asBytes(&seeds));
    defer std.crypto.secureZero(u8, std.mem.asBytes(&seeds));
    var identity = try dtls.Identity.init(.{
        .private_seed = seeds[0],
        .now_sec = @intCast(Io.Clock.real.now(io).toSeconds()),
    });
    defer identity.clear();
    var answer_source: [sdp.bytes_max]u8 = undefined;
    var answer = try make_answer(&offer, &identity, seeds[1], socket.address, &answer_source);
    defer std.crypto.secureZero(u8, std.mem.asBytes(&answer.credentials));
    const now = now_ms(io);
    var connection = try make_connection(space, &identity, &offer, &answer, &seeds, now);
    defer connection.cancel();
    var driver: socket_driver.Driver = .{ .io = io, .socket = socket, .connection = &connection };
    var stream: stream_module.Stream = .{
        .connection = &connection,
        .io = io,
        .driver = driver.interface(),
        .timeout = .{ .deadline = .{
            .clock = .awake,
            .raw = Io.Clock.awake.now(io).addDuration(.fromSeconds(30)),
        } },
    };
    var session: seed.Session = .{};
    defer session.cancel();
    try session.init(seed_space, try load(io, args[3], &seed_space.source), .{
        .peer_id = peer_id,
        .now_ms = now,
        .deadline_ms = now + 30000,
    });
    if (session.total_bytes != content.len) return error.SourceLengthMismatch;
    try verify_source(&session, content, io);
    try report_answer(io, answer.source, session.peer_id);
    try serve(&session, &stream, content);
}

fn make_answer(
    offer: *const sdp.Description,
    identity: *const dtls.Identity,
    entropy: [32]u8,
    address: Io.net.IpAddress,
    output: []u8,
) !sdp.Description {
    var ufrag: [8]u8 = undefined;
    var password: [64]u8 = undefined;
    const local: [1]sdp.LocalCandidate = .{.{ .candidate = .{ .address = address } }};
    const source = try sdp.encode(.{
        .kind = .answer,
        .setup = .active,
        .credentials = try credentials.Credentials.init(.{
            .ufrag = try std.fmt.bufPrint(&ufrag, "{x}", .{entropy[0..4]}),
            .password = try std.fmt.bufPrint(&password, "{x}", .{&entropy}),
        }),
        .fingerprint = identity.fingerprint,
        .mid = offer.mid.bytes(offer.source),
        .candidates = &local,
        .session_id = 1,
    }, output);
    return sdp.parse(source, .answer);
}

fn make_connection(
    space: *rtc.Workspace,
    identity: *const dtls.Identity,
    offer: *const sdp.Description,
    answer: *const sdp.Description,
    seeds: *const [6][32]u8,
    now: u64,
) !rtc.Connection {
    const tag = std.mem.readInt(u32, seeds[2][0..4], .big);
    return rtc.Connection.init_sdp(space, .{
        .transport = .{
            .ice = .{
                .local = answer.credentials,
                .remote = offer.credentials,
                .seed = seeds[2],
                .tiebreaker = 1,
                .role = .controlled,
                .now_ms = now,
                .connect_timeout_ms = 30000,
            },
            .dtls = .{
                .identity = identity,
                .trusted_peer = offer.fingerprint,
                .random = seeds[3],
                .ephemeral_seed = seeds[4],
                .now_ms = now,
                .timeout_ms = 30000,
            },
        },
        .association = .{
            .authentication = .{ .key = seeds[2], .binding = seeds[3] },
            .local_port = 5000,
            .remote_port = offer.sctp_port,
            .local_tag = if (tag == 0) 1 else tag,
            .initial_tsn = std.mem.readInt(u32, seeds[4][0..4], .big),
            .receiver_window_bytes = sctp.receive.window_bytes,
            .now_ms = now,
            .role = .initiator,
            .timeout_ms = 30000,
        },
    }, .{ .local = answer, .remote = offer, .local_offer = false });
}

fn verify_source(session: *seed.Session, content: []const u8, io: Io) !void {
    while (session.action() == .read) try supply(session, content, io);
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

fn serve(session: *seed.Session, stream: *stream_module.Stream, content: []const u8) !void {
    while (!stream.connection.opened()) {
        try stream.driver.progress(stream.driver.context, stream.timeout);
        if (stream.loan == null) stream.loan = try stream.connection.next_message();
    }
    try session.begin_peer(now_ms(stream.io));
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
    var buffer: [512]u8 = undefined;
    var writer = Io.File.stdout().writer(stream.io, &buffer);
    try writer.interface.print(
        "{{\"event\":\"sent\",\"verified\":{d},\"uploaded\":{d}}}\n",
        .{ session.verified_bytes, session.uploaded_bytes },
    );
    try writer.interface.flush();
}

fn report_answer(io: Io, source: []const u8, peer_id: [20]u8) !void {
    var buffer: [4096]u8 = undefined;
    var writer = Io.File.stdout().writer(io, &buffer);
    try writer.interface.print("{{\"event\":\"answer\",\"peer_id\":\"{x}\",\"sdp\":", .{&peer_id});
    try std.json.Stringify.value(source, .{}, &writer.interface);
    try writer.interface.writeAll("}\n");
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
