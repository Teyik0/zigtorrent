const std = @import("std");
const websocket = @import("net/websocket/client.zig");
const signaling = @import("tracker/websocket_session.zig");
const runtime_module = @import("io/runtime.zig");
const chain = @import("crypto/chain.zig");
const Io = std.Io;
const Role = enum { offerer, seed };
const Workspace = struct {
    socket: websocket.Workspace,
    signaling: signaling.Workspace = .{},
    descriptions: [2][32768]u8 = undefined,
    output: [65536]u8 = undefined,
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
    if (args.len < 6 or args.len > 7) return error.InvalidArguments;
    const url = try websocket.wire.parse_url(args[1]);
    const address = try Io.net.IpAddress.parseLiteral(args[2]);
    const role = std.meta.stringToEnum(Role, args[3]) orelse return error.InvalidArguments;
    const workspace = try init.arena.allocator().create(Workspace);
    workspace.signaling = .{};
    const offer = try load(init.io, args[4], &workspace.descriptions[0]);
    const answer = try load(init.io, args[5], &workspace.descriptions[1]);
    var root_buffer: [chain.certificate_bytes_max]u8 = undefined;
    const root = if (args.len == 7) try load(init.io, args[6], &root_buffer) else &.{};
    const spans: [1]chain.Span = .{.{ .start = 0, .end = @intCast(root.len) }};
    var runtime: runtime_module.Runtime = undefined;
    try runtime.init();
    defer runtime.deinit();
    const io = runtime.io();
    const baseline = runtime.pool.snapshot();
    var connection = try websocket.Connection.connect(io, .{
        .url = url,
        .address = address,
        .timeout = deadline(io),
        .roots = .{ .bytes = root, .spans = if (root.len == 0) &.{} else &spans },
    }, &workspace.socket);
    defer connection.cancel();
    var session = signaling.Session.init(.{
        .info_hash = @splat(128),
        .peer_id = @splat(255),
        .offer_id = @splat(129),
    }, &workspace.signaling);
    defer session.cancel();
    var buffer: [4096]u8 = undefined;
    var writer = Io.File.stdout().writer(io, &buffer);
    try negotiate(&connection, &session, .{
        .role = role,
        .offer = offer,
        .answer = answer,
    }, &workspace.output, &writer.interface);
    try lifecycle(&connection, &session, role, &workspace.output);
    try connection.close(.{ .reason = "tracker-done" }, deadline(io));
    try writer.interface.print(
        "{{\"event\":\"stopped\",\"state\":\"{s}\",\"close_sent\":{}," ++
            "\"close_received\":{},\"pool_calls_after_startup\":{d}," ++
            "\"session_bytes\":{d},\"signaling_workspace_bytes\":{d}}}\n",
        .{
            @tagName(session.state),
            connection.close_sent,
            connection.close_received,
            runtime.pool.snapshot().calls - baseline.calls,
            @sizeOf(signaling.Session),
            @sizeOf(signaling.Workspace),
        },
    );
    try writer.interface.flush();
}

const Negotiation = struct { role: Role, offer: []const u8, answer: []const u8 };

fn negotiate(
    connection: *websocket.Connection,
    session: *signaling.Session,
    options: Negotiation,
    output: []u8,
    writer: *Io.Writer,
) !void {
    const message = if (options.role == .offerer)
        try session.start_offer(options.offer, .{
            .now_ms = now_ms(connection.io),
            .timeout_ms = 5000,
            .left_bytes = null,
        }, output)
    else
        try session.start_seed(now_ms(connection.io), output);
    try send(connection, message);
    for (0..16) |_| {
        const event = try receive(connection, session);
        switch (event) {
            .offer => |offer| {
                if (options.role != .seed) return error.UnexpectedOffer;
                try report_signal(writer, "offer", &offer.remote_peer_id, offer.sdp);
                try session.release();
                const encoded = try session.answer(options.answer, now_ms(connection.io), output);
                try send(connection, encoded);
                return;
            },
            .answer => |answer| {
                if (options.role != .offerer) return error.UnexpectedAnswer;
                try report_signal(writer, "answer", &answer.remote_peer_id, answer.sdp);
                try session.release();
                return;
            },
            .failure => return error.TrackerRejected,
            .update, .ignored, .busy => {},
        }
    }
    return error.TrackerSignalBudgetExceeded;
}

fn report_signal(
    writer: *Io.Writer,
    kind: []const u8,
    peer_id: []const u8,
    source: []const u8,
) !void {
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(source, &hash, .{});
    try writer.print("{{\"event\":\"signal\",\"kind\":\"{s}\",\"peer_id\":\"{x}\"," ++
        "\"sdp_sha256\":\"{x}\"}}\n", .{ kind, peer_id, &hash });
    try writer.flush();
}

fn lifecycle(
    connection: *websocket.Connection,
    session: *signaling.Session,
    role: Role,
    output: []u8,
) !void {
    const counters: signaling.Counters = .{
        .left_bytes = 0,
        .downloaded_bytes = if (role == .offerer) 512 else 0,
        .uploaded_bytes = if (role == .seed) 256 else 0,
    };
    try send(connection, try session.update(counters, .{
        .now_ms = now_ms(connection.io),
    }, output));
    try await_update(connection, session);
    if (role == .offerer) {
        try send(connection, try session.update(counters, .{
            .now_ms = now_ms(connection.io),
            .completed = true,
        }, output));
        try await_update(connection, session);
    }
    try send(connection, try session.stop(now_ms(connection.io), output));
    const reply = try connection.read(deadline(connection.io)) orelse
        return error.TrackerClosed;
    if (reply.kind != .text) return error.InvalidTrackerMessage;
    try connection.release();
}

fn await_update(connection: *websocket.Connection, session: *signaling.Session) !void {
    for (0..16) |_| {
        switch (try receive(connection, session)) {
            .update => return,
            .ignored, .busy => {},
            .failure => return error.TrackerRejected,
            else => return error.UnexpectedTrackerSignal,
        }
    }
    return error.TrackerSignalBudgetExceeded;
}

fn receive(connection: *websocket.Connection, session: *signaling.Session) !signaling.Event {
    const message = try connection.read(deadline(connection.io)) orelse
        return error.TrackerClosed;
    defer connection.release() catch {};
    if (message.kind != .text) return error.InvalidTrackerMessage;
    return session.receive(message.bytes, now_ms(connection.io));
}

fn send(connection: *websocket.Connection, bytes: []const u8) !void {
    try connection.send(.{ .kind = .text, .bytes = bytes }, deadline(connection.io));
}

fn now_ms(io: Io) u64 {
    const value = Io.Clock.awake.now(io).toMilliseconds();
    return @intCast(@max(0, value));
}

fn deadline(io: Io) Io.Timeout {
    return .{ .deadline = .{ .raw = Io.Clock.awake.now(io).addDuration(
        .fromMilliseconds(5000),
    ), .clock = .awake } };
}

fn load(io: Io, path: []const u8, output: []u8) ![]const u8 {
    const file = try Io.Dir.cwd().openFile(io, path, .{});
    defer file.close(io);
    var buffer: [1024]u8 = undefined;
    var reader = file.reader(io, &buffer);
    const count = try reader.interface.readSliceShort(output);
    _ = reader.interface.takeByte() catch |err| {
        if (err == error.EndOfStream) return output[0..count];
        return err;
    };
    return error.InputTooLarge;
}
