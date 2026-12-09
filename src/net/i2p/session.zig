const std = @import("std");
const testing_io = @import("../../io/testing.zig").io();
const Io = std.Io;
const sam = @import("sam.zig");
const destination = @import("destination.zig");
const tcp = @import("../tcp_deadline.zig");

pub const id_bytes_max = 64;
pub const private_text_bytes_max = sam.token_bytes_max;

pub const Options = struct {
    bridge: Io.net.IpAddress,
    timeout: Io.Timeout,
    session: sam.SessionCreate,
};

pub const Workspace = struct {
    line: sam.LineBuffer = .{},
    command: [sam.command_bytes_max]u8 = undefined,
    text: [destination.destination_text_bytes_max]u8 = undefined,
};

pub const Accepted = struct {
    stream: Io.net.Stream,
    remote: destination.Destination,
};

pub const Generated = struct {
    public: destination.Destination,
    private_text: []const u8,
};

pub const GeneratedBuffers = struct {
    public: [destination.destination_bytes_max]u8 = undefined,
    private_text: [private_text_bytes_max]u8 = undefined,
};

pub const Session = struct {
    io: Io,
    control: Io.net.Stream,
    bridge: Io.net.IpAddress,
    timeout: Io.Timeout,
    id_bytes: [id_bytes_max]u8 = undefined,
    id_len: u8 = 0,
    local_bytes: [destination.destination_bytes_max]u8 = undefined,
    local_len: u16 = 0,
    local_signature_type: u16 = 0,
    local_crypto_type: u16 = 0,

    pub fn create(io: Io, options: Options, workspace: *Workspace) !Session {
        if (options.session.id.len > id_bytes_max) return error.SamInvalidToken;
        try sam.validate_token(options.session.id);
        const control = try open_bridge(io, options.bridge, options.timeout, workspace);
        errdefer control.close(io);
        var result: Session = .{
            .io = io,
            .control = control,
            .bridge = options.bridge,
            .timeout = options.timeout,
            .id_len = @intCast(options.session.id.len),
        };
        @memcpy(result.id_bytes[0..result.id_len], options.session.id);
        const command = try sam.session_create(options.session, &workspace.command);
        try write_all(io, control, command, options.timeout);
        const reply = try read_reply(io, control, options.timeout, &workspace.line);
        try reply.check("SESSION", "STATUS");
        try sam.validate_value(try reply.require("DESTINATION"));
        const local = try result.lookup("ME", workspace, &result.local_bytes);
        result.local_len = @intCast(local.bytes.len);
        result.local_signature_type = local.signature_type;
        result.local_crypto_type = local.crypto_type;
        return result;
    }

    pub fn id(self: *const Session) []const u8 {
        return self.id_bytes[0..self.id_len];
    }

    pub fn local_destination(self: *const Session) destination.Destination {
        std.debug.assert(self.local_len >= destination.destination_bytes_min);
        return .{
            .bytes = self.local_bytes[0..self.local_len],
            .signature_type = self.local_signature_type,
            .crypto_type = self.local_crypto_type,
        };
    }

    pub fn lookup(
        self: *const Session,
        name: []const u8,
        workspace: *Workspace,
        output: []u8,
    ) !destination.Destination {
        const command = try sam.naming_lookup(name, &workspace.command);
        try write_all(self.io, self.control, command, self.timeout);
        const reply = try read_reply(self.io, self.control, self.timeout, &workspace.line);
        try reply.check("NAMING", "REPLY");
        const value = try reply.require("VALUE");
        return destination.decode_base64(value, output);
    }

    pub fn connect(
        self: *const Session,
        remote: destination.Destination,
        workspace: *Workspace,
    ) !Io.net.Stream {
        const stream = try open_bridge(self.io, self.bridge, self.timeout, workspace);
        errdefer stream.close(self.io);
        const text = try remote.encode_base64(&workspace.text);
        const command = try sam.stream_connect(self.id(), text, &workspace.command);
        try write_all(self.io, stream, command, self.timeout);
        const reply = try read_reply(self.io, stream, self.timeout, &workspace.line);
        try reply.check("STREAM", "STATUS");
        return stream;
    }

    pub fn accept(
        self: *const Session,
        workspace: *Workspace,
        incoming_timeout: Io.Timeout,
        remote_output: []u8,
    ) !Accepted {
        const stream = try open_bridge(self.io, self.bridge, self.timeout, workspace);
        errdefer stream.close(self.io);
        const command = try sam.stream_accept(self.id(), &workspace.command);
        try write_all(self.io, stream, command, self.timeout);
        const reply = try read_reply(self.io, stream, self.timeout, &workspace.line);
        try reply.check("STREAM", "STATUS");
        const line = try read_line(self.io, stream, incoming_timeout, &workspace.line);
        const incoming = try sam.parse_accepted(line);
        const remote = try destination.decode_base64(incoming.destination, remote_output);
        return .{ .stream = stream, .remote = remote };
    }

    pub fn close(self: *Session) void {
        self.control.close(self.io);
        self.local_len = 0;
        self.id_len = 0;
    }
};

pub const GenerateOptions = struct {
    bridge: Io.net.IpAddress,
    timeout: Io.Timeout,
    signature_type: u16 = destination.signature_type_ed25519,
};

pub fn generate_destination(
    io: Io,
    options: GenerateOptions,
    workspace: *Workspace,
    buffers: *GeneratedBuffers,
) !Generated {
    const stream = try open_bridge(io, options.bridge, options.timeout, workspace);
    defer stream.close(io);
    const command = try sam.dest_generate(options.signature_type, &workspace.command);
    try write_all(io, stream, command, options.timeout);
    const reply = try read_reply(io, stream, options.timeout, &workspace.line);
    try reply.expect("DEST", "REPLY");
    if (reply.get("RESULT") != null) try (try reply.result()).check();
    const private_text = try reply.require("PRIV");
    try sam.validate_value(private_text);
    if (private_text.len > buffers.private_text.len) return error.BufferTooSmall;
    const public = try destination.decode_base64(try reply.require("PUB"), &buffers.public);
    @memcpy(buffers.private_text[0..private_text.len], private_text);
    return .{ .public = public, .private_text = buffers.private_text[0..private_text.len] };
}

fn open_bridge(
    io: Io,
    bridge: Io.net.IpAddress,
    timeout: Io.Timeout,
    workspace: *Workspace,
) !Io.net.Stream {
    const stream = try tcp.connect(io, bridge, timeout);
    errdefer stream.close(io);
    try write_all(io, stream, try sam.hello(&workspace.command), timeout);
    const reply = try read_reply(io, stream, timeout, &workspace.line);
    try sam.check_hello(&reply);
    return stream;
}

fn read_reply(
    io: Io,
    stream: Io.net.Stream,
    timeout: Io.Timeout,
    line: *sam.LineBuffer,
) !sam.Reply {
    return sam.Reply.parse(try read_line(io, stream, timeout, line));
}

fn read_line(
    io: Io,
    stream: Io.net.Stream,
    timeout: Io.Timeout,
    line: *sam.LineBuffer,
) ![]const u8 {
    line.len = 0;
    while (true) {
        var byte: [1]u8 = undefined;
        var slices = [_][]u8{&byte};
        const result = try io.operateTimeout(.{ .net_read = .{
            .socket_handle = stream.socket.handle,
            .data = &slices,
        } }, timeout);
        if ((try result.net_read).data_len == 0) return error.SamConnectionClosed;
        if (try line.push(byte[0])) |complete| return complete;
    }
}

pub fn write_all(io: Io, stream: Io.net.Stream, bytes: []const u8, timeout: Io.Timeout) !void {
    var offset: usize = 0;
    while (offset < bytes.len) {
        const result = try io.operateTimeout(.{ .net_write = .{
            .socket_handle = stream.socket.handle,
            .data = &.{bytes[offset..]},
            .header = &.{},
        } }, timeout);
        const count = try result.net_write;
        if (count == 0) return error.EndOfStream;
        offset += count;
    }
}

pub fn read_exact(io: Io, stream: Io.net.Stream, output: []u8, timeout: Io.Timeout) !void {
    var offset: usize = 0;
    while (offset < output.len) {
        var slices = [_][]u8{output[offset..]};
        const result = try io.operateTimeout(.{ .net_read = .{
            .socket_handle = stream.socket.handle,
            .data = &slices,
        } }, timeout);
        const count = (try result.net_read).data_len;
        if (count == 0) return error.EndOfStream;
        offset += count;
    }
}

const fake = @import("testing/fake_sam.zig");
const handshake = @import("../../peer/handshake.zig");

fn test_timeout() Io.Timeout {
    return .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(5) } };
}

fn start_session(io: Io, bridge: *fake.Bridge, name: []const u8) !Session {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    workspace.* = .{};
    return Session.create(io, .{
        .bridge = bridge.address(),
        .timeout = test_timeout(),
        .session = .{ .id = name },
    }, workspace);
}

test "I2P session: handshake session create and naming lookup through fake SAM" {
    const io = testing_io;
    var bridge = try fake.Bridge.init(io, .none);
    defer bridge.deinit();
    try bridge.start();
    var session = try start_session(io, &bridge, "alpha");
    defer session.close();
    const local = session.local_destination();
    try std.testing.expectEqualSlices(u8, bridge.destination_of(0), local.bytes);
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    workspace.* = .{};
    var output: [destination.destination_bytes_max]u8 = undefined;
    const found = try session.lookup("peer.i2p", workspace, &output);
    try std.testing.expectEqualSlices(u8, bridge.named_destination(), found.bytes);
    try std.testing.expectError(
        error.SamKeyNotFound,
        session.lookup("missing.i2p", workspace, &output),
    );
    var buffers: GeneratedBuffers = .{};
    const generated = try generate_destination(io, .{
        .bridge = bridge.address(),
        .timeout = test_timeout(),
    }, workspace, &buffers);
    try std.testing.expectEqualSlices(u8, bridge.named_destination(), generated.public.bytes);
    try std.testing.expectEqualStrings(fake.private_text, generated.private_text);
}

test "I2P session: SAM error replies surface explicit errors" {
    const io = testing_io;
    const cases = [_]struct { fake.Fault, anyerror }{
        .{ .noversion, error.SamNoVersion },
        .{ .duplicated_id, error.SamDuplicatedId },
        .{ .i2p_error, error.SamI2pError },
        .{ .invalid_key, error.SamInvalidKey },
        .{ .truncated, error.SamConnectionClosed },
        .{ .garbage, error.SamUnexpectedReply },
    };
    for (cases) |case| {
        var bridge = try fake.Bridge.init(io, case[0]);
        defer bridge.deinit();
        try bridge.start();
        try std.testing.expectError(case[1], start_session(io, &bridge, "alpha"));
    }
}

test "I2P session: connect errors and accept timeout reply" {
    const io = testing_io;
    const cases = [_]struct { fake.Fault, anyerror }{
        .{ .cant_reach_peer, error.SamCantReachPeer },
        .{ .timeout, error.SamTimeout },
        .{ .connect_invalid_key, error.SamInvalidKey },
    };
    for (cases) |case| {
        var bridge = try fake.Bridge.init(io, case[0]);
        defer bridge.deinit();
        try bridge.start();
        var session = try start_session(io, &bridge, "alpha");
        defer session.close();
        const workspace = try std.testing.allocator.create(Workspace);
        defer std.testing.allocator.destroy(workspace);
        workspace.* = .{};
        var remote: [destination.destination_bytes_min + 4]u8 = undefined;
        const peer = try destination.test_destination(77, &remote);
        try std.testing.expectError(case[1], session.connect(peer, workspace));
        if (case[0] == .timeout) {
            var output: [destination.destination_bytes_max]u8 = undefined;
            try std.testing.expectError(
                error.SamTimeout,
                session.accept(workspace, test_timeout(), &output),
            );
        }
    }
}

const AcceptTask = struct {
    session: *const Session,
    workspace: Workspace = .{},
    remote: [destination.destination_bytes_max]u8 = undefined,
    accepted: ?Accepted = null,
    failure: ?anyerror = null,

    fn run(self: *AcceptTask) Io.Cancelable!void {
        const timeout = test_timeout();
        self.accepted = self.session.accept(&self.workspace, timeout, &self.remote) catch |err| {
            self.failure = err;
            return;
        };
    }
};

fn exchange_handshake(io: Io, stream: Io.net.Stream, peer_id: [20]u8) ![20]u8 {
    var local: [handshake.handshake_bytes_len]u8 = undefined;
    const encoded = try handshake.encode_handshake(.{
        .info_hash = @splat(0x5a),
        .peer_id = peer_id,
    }, &local);
    try write_all(io, stream, encoded, test_timeout());
    var remote: [handshake.handshake_bytes_len]u8 = undefined;
    try read_exact(io, stream, &remote, test_timeout());
    const decoded = try handshake.decode_handshake(&remote, .{ .info_hash = @splat(0x5a) });
    return decoded.handshake.peer_id;
}

test "I2P session: two zig peers exchange peer wire bytes over SAM bridged streams" {
    const io = testing_io;
    var bridge = try fake.Bridge.init(io, .none);
    defer bridge.deinit();
    try bridge.start();
    var seeder = try start_session(io, &bridge, "seeder");
    defer seeder.close();
    var leecher = try start_session(io, &bridge, "leecher");
    defer leecher.close();
    const task = try std.testing.allocator.create(AcceptTask);
    defer std.testing.allocator.destroy(task);
    task.* = .{ .session = &seeder };
    var future = try io.concurrent(AcceptTask.run, .{task});
    defer future.cancel(io) catch {};
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    workspace.* = .{};
    const outgoing = try leecher.connect(seeder.local_destination(), workspace);
    defer outgoing.close(io);
    try future.await(io);
    if (task.failure) |failure| return failure;
    const incoming = task.accepted.?;
    defer incoming.stream.close(io);
    try std.testing.expectEqualSlices(u8, leecher.local_destination().bytes, incoming.remote.bytes);
    var group: Io.Group = .init;
    defer group.cancel(io);
    const PeerSide = struct {
        fn run(stream: Io.net.Stream, result: *[20]u8, failure: *?anyerror) Io.Cancelable!void {
            const peer_id = "-ZT0001-seeder000000".*;
            result.* = exchange_handshake(testing_io, stream, peer_id) catch |err| {
                failure.* = err;
                return;
            };
        }
    };
    var seeder_view: [20]u8 = undefined;
    var seeder_failure: ?anyerror = null;
    try group.concurrent(io, PeerSide.run, .{ incoming.stream, &seeder_view, &seeder_failure });
    const leecher_view = try exchange_handshake(io, outgoing, "-ZT0001-leecher00000".*);
    try group.await(io);
    if (seeder_failure) |failure| return failure;
    try std.testing.expectEqualSlices(u8, "-ZT0001-seeder000000", &leecher_view);
    try std.testing.expectEqualSlices(u8, "-ZT0001-leecher00000", &seeder_view);
    var piece: [16384 + 13]u8 = undefined;
    std.mem.writeInt(u32, piece[0..4], 16384 + 9, .big);
    piece[4] = 7;
    @memset(piece[5..13], 0);
    for (piece[13..], 0..) |*byte, index| byte.* = @truncate(index * 7);
    try write_all(io, incoming.stream, &piece, test_timeout());
    var received: [piece.len]u8 = undefined;
    try read_exact(io, outgoing, &received, test_timeout());
    try std.testing.expectEqualSlices(u8, &piece, &received);
}
