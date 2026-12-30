const std = @import("std");
const testing_io = @import("../../io/testing.zig").io();
const rtc = @import("transport.zig");
const sctp = @import("../sctp/root.zig");
const keys = @import("../dtls/keys.zig");
const sdp = @import("sdp.zig");

pub const datagram_bytes_max = 2048;
pub const control_bytes_max = 512;
const ChunkOutcome = enum { next, stop };
pub const Workspace = struct {
    dtls: rtc.Workspace,
    receive: sctp.receive.Workspace,
    send: sctp.send.Workspace,
    packet: [sctp.packet.packet_bytes_max]u8,
    chunk: [sctp.send.mtu_bytes_max]u8,
    indices: [sctp.packet.chunks_max]sctp.packet.Chunk,
};

const Fixture = struct {
    identities: [2]@import("../dtls/identity.zig").Identity,
    workspaces: [2]*Workspace,
    connections: [2]Connection,
    buffers: [2][datagram_bytes_max]u8 = undefined,
    now_ms: u64 = 0,

    fn init(self: *Fixture, wrong_fingerprint: bool) !void {
        return self.init_at(wrong_fingerprint, 0);
    }

    fn init_at(self: *Fixture, wrong_fingerprint: bool, now_ms: u64) !void {
        self.now_ms = now_ms;
        self.workspaces[0] = try std.testing.allocator.create(Workspace);
        errdefer std.testing.allocator.destroy(self.workspaces[0]);
        self.workspaces[1] = try std.testing.allocator.create(Workspace);
        errdefer std.testing.allocator.destroy(self.workspaces[1]);
        for (&self.identities, 0..) |*identity, index| identity.* = try .init(.{
            .private_seed = @splat(@intCast(index + 1)),
            .now_sec = 1793741712,
        });
        const ice = @import("../ice/agent.zig");
        const credentials = [2]ice.Credentials{
            try .init(.{ .ufrag = "aaaa", .password = "aaaaaaaaaaaaaaaaaaaaaa" }),
            try .init(.{ .ufrag = "bbbb", .password = "bbbbbbbbbbbbbbbbbbbbbb" }),
        };
        for (&self.connections, 0..) |*connection, index| {
            var fingerprint = self.identities[1 - index].fingerprint;
            if (wrong_fingerprint and index == 0) fingerprint.hash[0] ^= 1;
            connection.* = try Connection.init(self.workspaces[index], .{
                .transport = .{
                    .ice = .{
                        .local = credentials[index],
                        .remote = credentials[1 - index],
                        .seed = @splat(@intCast(index + 3)),
                        .tiebreaker = index + 1,
                        .role = if (index == 0) .controlling else .controlled,
                        .now_ms = now_ms,
                        .connect_timeout_ms = 60000,
                    },
                    .dtls = .{
                        .identity = &self.identities[index],
                        .trusted_peer = fingerprint,
                        .random = @splat(@intCast(index + 5)),
                        .ephemeral_seed = @splat(@intCast(index + 7)),
                        .now_ms = now_ms,
                        .timeout_ms = 60000,
                    },
                    .dtls_role = if (index == 0) .client else .server,
                    .server_cookie_key = if (index == 1) @as([32]u8, @splat(9)) else null,
                },
                .association = test_association(index, now_ms),
                .open_channel = index == 0,
            });
            _ = try connection.transport.add_local(.{ .address = test_address(index) });
            _ = try connection.transport.add_remote(.{ .address = test_address(1 - index) });
        }
    }

    fn deinit(self: *Fixture) void {
        for (&self.connections, &self.identities, self.workspaces) |*connection, *identity, space| {
            connection.cancel();
            identity.clear();
            std.testing.allocator.destroy(space);
        }
    }

    fn pump(self: *Fixture) !void {
        for (0..8) |_| {
            for (&self.connections, 0..) |*connection, index| {
                const action = try connection.poll(self.now_ms, &self.buffers[index]) orelse
                    continue;
                try self.connections[1 - index].receive(.{
                    .local_socket = 0,
                    .from = test_address(index),
                    .bytes = action.bytes,
                    .now_ms = self.now_ms,
                });
            }
        }
        self.now_ms += 10;
    }

    fn inject(self: *Fixture, chunks: []const sctp.packet.Input) !void {
        const state = self.connections[0].association.?.negotiated.?;
        var packet: [512]u8 = undefined;
        const bytes = try sctp.packet.encode(.{
            .header = .{
                .source_port = state.local_port,
                .destination_port = state.remote_port,
                .verification_tag = state.remote_tag,
            },
            .chunks = chunks,
        }, &packet);
        const datagram = try self.connections[0].transport.write_application(.{
            .bytes = bytes,
            .now_ms = self.now_ms,
        }, &self.buffers[0]);
        try self.connections[1].receive(.{
            .local_socket = 0,
            .from = test_address(0),
            .bytes = datagram.bytes,
            .now_ms = self.now_ms,
        });
    }

    fn connect(self: *Fixture) !void {
        for (0..6000) |_| {
            try self.pump();
            for (&self.connections) |*connection|
                try std.testing.expectEqual(null, try connection.next_message());
            if (self.connections[0].opened() and self.connections[1].opened()) return;
        }
        return error.TestConnectionTimeout;
    }
};

fn test_address(index: usize) std.Io.net.IpAddress {
    return .{ .ip4 = .loopback(@intCast(40001 + index)) };
}

fn test_association(index: usize, now_ms: u64) sctp.establish.Options {
    return .{
        .authentication = .{ .key = @splat(10), .binding = @splat(11) },
        .local_port = 5000,
        .remote_port = 5000,
        .local_tag = @intCast(index + 100),
        .initial_tsn = @intCast(index + 200),
        .receiver_window_bytes = sctp.receive.window_bytes,
        .now_ms = now_ms,
        .role = if (index == 0) .initiator else .responder,
    };
}

test "rtc connection: authenticated duplex messages queue pressure and borrow lifetime" {
    var fixture: Fixture = undefined;
    try fixture.init(false);
    defer fixture.deinit();
    try fixture.connect();
    try fixture.connections[0].send("authenticated bytes", fixture.now_ms);
    try fixture.connections[0].send("second message", fixture.now_ms);
    const largest: [sctp.send.message_bytes_max]u8 = @splat(0);
    try std.testing.expectError(
        error.SctpSendQueueFull,
        fixture.connections[0].send(&largest, fixture.now_ms),
    );
    for (0..10) |_| try fixture.pump();
    const loan = (try fixture.connections[1].next_message()) orelse return error.TestNoMessage;
    try std.testing.expectEqualStrings("authenticated bytes", loan.bytes);
    try std.testing.expectError(error.SctpBorrowBusy, fixture.connections[1].next_message());
    try std.testing.expectError(
        error.SctpStaleBorrow,
        fixture.connections[1].release(loan.token + 1),
    );
    try fixture.connections[1].release(loan.token);
    const second = (try fixture.connections[1].next_message()) orelse return error.TestNoMessage;
    try std.testing.expectEqualStrings("second message", second.bytes);
    try fixture.connections[1].release(second.token);
    try fixture.connections[1].send("", fixture.now_ms);
    for (0..10) |_| try fixture.pump();
    const empty = (try fixture.connections[0].next_message()) orelse return error.TestNoMessage;
    try std.testing.expectEqual(@as(usize, 0), empty.bytes.len);
    fixture.connections[0].cancel();
    try std.testing.expect(!fixture.connections[0].opened());
    try std.testing.expectError(error.RtcCanceled, fixture.connections[0].release(empty.token));
    const receive_bytes = std.mem.asBytes(&fixture.workspaces[0].receive);
    try std.testing.expect(std.mem.allEqual(u8, receive_bytes, 0));
}

test "rtc connection: heartbeat error and unknown chunks follow RFC 9260 without failing" {
    var fixture: Fixture = undefined;
    try fixture.init(false);
    defer fixture.deinit();
    try fixture.connect();
    for (0..10) |_| try fixture.pump();
    const peer = &fixture.connections[1];
    const info = "\x00\x01\x00\x08ping";
    try fixture.inject(&.{.{ .kind = 4, .value = info }});
    try std.testing.expectEqual(@as(u8, 5), peer.control_kind);
    try std.testing.expectEqualStrings(info, peer.control[0..peer.control_len]);
    for (0..4) |_| try fixture.pump();
    try std.testing.expectEqual(@as(u16, 0), peer.control_len);
    try fixture.inject(&.{
        .{ .kind = 9, .value = "\x00\x0d\x00\x04" },
        .{ .kind = 0x40, .value = "x" },
        .{ .kind = 4, .value = info },
    });
    try std.testing.expectEqual(@as(u8, 9), peer.control_kind);
    const report = "\x00\x06\x00\x09\x40\x00\x00\x05x";
    try std.testing.expectEqualSlices(u8, report, peer.control[0..peer.control_len]);
    for (0..4) |_| try fixture.pump();
    try fixture.inject(&.{ .{ .kind = 0x80, .value = "" }, .{ .kind = 4, .value = info } });
    try std.testing.expectEqual(@as(u8, 5), peer.control_kind);
    for (0..4) |_| try fixture.pump();
    try fixture.connections[0].send("after control chunks", fixture.now_ms);
    for (0..10) |_| try fixture.pump();
    const loan = (try peer.next_message()) orelse return error.TestNoMessage;
    try std.testing.expectEqualStrings("after control chunks", loan.bytes);
    try peer.release(loan.token);
}

fn transfer_byte(offset: usize) u8 {
    return @truncate(offset ^ (offset >> 8) ^ (offset >> 16) ^ 0x5a);
}

fn drain_transfer(connection: *Connection, received_bytes: *usize) !void {
    while (try connection.next_message()) |loan| {
        for (loan.bytes, received_bytes.*..) |byte, offset| {
            if (byte != transfer_byte(offset)) return error.TestTransferCorrupted;
        }
        received_bytes.* += loan.bytes.len;
        try connection.release(loan.token);
    }
}

test "rtc connection: more than 16 MiB crosses one association with pipelined messages" {
    var fixture: Fixture = undefined;
    try fixture.init(false);
    defer fixture.deinit();
    try fixture.connect();
    const message_bytes = 16384;
    const total_bytes = 17 * 1024 * 1024;
    var message: [message_bytes]u8 = undefined;
    var sent_bytes: usize = 0;
    var received_bytes: usize = 0;
    var queued_max: u8 = 0;
    for (0..40000) |_| {
        while (sent_bytes < total_bytes) {
            for (&message, sent_bytes..) |*byte, offset| byte.* = transfer_byte(offset);
            fixture.connections[0].send(&message, fixture.now_ms) catch |err| {
                if (err != error.SctpSendQueueFull) return err;
                break;
            };
            sent_bytes += message_bytes;
        }
        queued_max = @max(queued_max, fixture.connections[0].sender.?.count);
        try fixture.pump();
        try drain_transfer(&fixture.connections[1], &received_bytes);
        if (received_bytes == total_bytes) break;
    } else return error.TestTransferTimeout;
    const established = fixture.connections[1].association.?;
    try std.testing.expect(established.received < sctp.establish.packets_max);
    try std.testing.expect(queued_max > 15);
    try std.testing.expect(fixture.connections[0].opened() and fixture.connections[1].opened());
}

test "rtc connection: peer SHUTDOWN or stream reset closes the connection cleanly" {
    for ([_]u8{ 7, 130 }) |kind| {
        var fixture: Fixture = undefined;
        try fixture.init(false);
        defer fixture.deinit();
        try fixture.connect();
        try std.testing.expectError(
            error.RtcClosed,
            fixture.inject(&.{.{ .kind = kind, .value = "\x00\x00\x00\x00" }}),
        );
        const failure = fixture.connections[1].failure;
        try std.testing.expectEqual(@as(?anyerror, error.RtcClosed), failure);
    }
}

test "rtc connection: wrong SDP fingerprint cannot establish a channel" {
    var fixture: Fixture = undefined;
    try fixture.init(true);
    defer fixture.deinit();
    try std.testing.expectError(error.DtlsFingerprintMismatch, fixture.connect());
    try std.testing.expect(!fixture.connections[0].opened());
    try std.testing.expectEqual(null, fixture.connections[0].sender);
    try std.testing.expectEqual(null, fixture.connections[0].receiver);
}

test "rtc connection: output capacity and alias failures preserve the initial state" {
    var fixture: Fixture = undefined;
    try fixture.init(false);
    defer fixture.deinit();
    const connection = &fixture.connections[0];
    try std.testing.expectError(error.BufferTooSmall, connection.poll(0, &.{}));
    try std.testing.expectError(
        error.RtcAliasedBuffer,
        connection.poll(0, &fixture.workspaces[0].packet),
    );
    try std.testing.expectEqual(null, connection.association);
    try std.testing.expect(!connection.transport.ice.started);
    try std.testing.expectError(error.RtcChannelNotOpen, connection.send("early", 0));
    try std.testing.expectError(error.RtcEmptyDatagram, connection.receive(.{
        .local_socket = 0,
        .from = test_address(1),
        .bytes = "",
        .now_ms = 0,
    }));
}

test "rtc connection: fragmented 64KiB message recovers one lost encrypted datagram" {
    var fixture: Fixture = undefined;
    try fixture.init(false);
    defer fixture.deinit();
    try fixture.connect();
    for (0..10) |_| try fixture.pump();
    var source: [sctp.send.message_bytes_max]u8 = undefined;
    for (&source, 0..) |*byte, index| byte.* = @truncate(index * 13 + 7);
    try fixture.connections[0].send(&source, fixture.now_ms);
    const dropped = (try fixture.connections[0].poll(fixture.now_ms, &fixture.buffers[0])) orelse
        return error.TestNoDatagram;
    try std.testing.expectEqual(rtc.Protocol.dtls, dropped.protocol);
    fixture.now_ms += 10;
    for (0..2000) |_| {
        try fixture.pump();
        const loan = try fixture.connections[1].next_message() orelse continue;
        try std.testing.expectEqualSlices(u8, &source, loan.bytes);
        try fixture.connections[1].release(loan.token);
        try std.testing.expect(fixture.connections[0].sender.?.retransmitted > 0);
        return;
    }
    return error.TestMessageTimeout;
}
pub const Options = struct {
    transport: rtc.Options,
    association: sctp.establish.Options,
    open_channel: bool = false,
    message_bytes_max: u32 = sctp.send.message_bytes_max,
};

test "rtc connection: negotiated SDP carries an authenticated BEP3 handshake" {
    var fixture: Fixture = undefined;
    try fixture.init(false);
    defer fixture.deinit();
    var sources: [2][2048]u8 = undefined;
    var descriptions: [2]sdp.Description = undefined;
    for (&descriptions, 0..) |*description, index| {
        const local = [1]sdp.LocalCandidate{.{ .candidate = .{
            .address = test_address(index),
        } }};
        const source = try sdp.encode(.{
            .kind = if (index == 0) .offer else .answer,
            .setup = if (index == 0) .actpass else .passive,
            .credentials = fixture.connections[index].options.transport.ice.local,
            .fingerprint = fixture.identities[index].fingerprint,
            .mid = "data",
            .candidates = &local,
            .session_id = index + 1,
            .max_message_size = 1024,
        }, &sources[index]);
        description.* = try sdp.parse(source, if (index == 0) .offer else .answer);
    }
    defer for (&descriptions) |*description|
        std.crypto.secureZero(u8, std.mem.asBytes(&description.credentials));
    for (&fixture.connections, 0..) |*connection, index| {
        const options = connection.options;
        connection.cancel();
        connection.* = try Connection.init_sdp(fixture.workspaces[index], options, .{
            .local = &descriptions[index],
            .remote = &descriptions[1 - index],
            .local_offer = index == 0,
        });
    }
    try fixture.connect();
    const wire = @import("../../peer/handshake.zig");
    var encoded: [wire.handshake_bytes_len]u8 = undefined;
    const identity: wire.Handshake = .{ .info_hash = @splat(17), .peer_id = @splat(33) };
    try fixture.connections[0].send(try wire.encode_handshake(identity, &encoded), fixture.now_ms);
    for (0..100) |_| {
        try fixture.pump();
        const loan = try fixture.connections[1].next_message() orelse continue;
        const decoded = try wire.decode_handshake(loan.bytes, .{
            .info_hash = identity.info_hash,
            .peer_id = identity.peer_id,
        });
        try std.testing.expectEqual(@as(usize, 68), decoded.consumed_bytes);
        try fixture.connections[1].release(loan.token);
        const excessive: [1025]u8 = @splat(0);
        try std.testing.expectError(
            error.RtcMessageTooLarge,
            fixture.connections[0].send(&excessive, fixture.now_ms),
        );
        return;
    }
    return error.TestHandshakeTimeout;
}
pub const Borrow = struct { bytes: []const u8, token: u64 };

const SocketDriver = @import("socket_driver.zig").Driver;

fn bind_drivers(
    fixture: *Fixture,
    sockets: *const [2]std.Io.net.Socket,
    drivers: *[2]SocketDriver,
) !void {
    const io = testing_io;
    for (&fixture.connections, 0..) |*connection, index| {
        const options = connection.options;
        connection.cancel();
        connection.* = try Connection.init(fixture.workspaces[index], options);
        _ = try connection.transport.add_local(.{ .address = sockets[index].address });
        _ = try connection.transport.add_remote(.{ .address = sockets[1 - index].address });
        drivers[index] = .{ .io = io, .socket = sockets[index], .connection = connection };
    }
}

fn open_drivers(fixture: *Fixture, drivers: *[2]SocketDriver, timeout: std.Io.Timeout) !void {
    for (0..128) |_| {
        for (drivers) |*driver| try driver.advance(timeout);
        for (&fixture.connections) |*connection| _ = try connection.next_message();
        if (fixture.connections[0].opened() and fixture.connections[1].opened()) return;
    }
    return error.TestConnectionTimeout;
}

fn bind_loopback() !std.Io.net.Socket {
    const address: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    return address.bind(testing_io, .{ .mode = .dgram, .protocol = .udp });
}

fn seconds_from_now(seconds: i64) std.Io.Timeout {
    return .{ .deadline = .{
        .clock = .awake,
        .raw = std.Io.Clock.awake.now(testing_io).addDuration(.fromSeconds(seconds)),
    } };
}

test "rtc connection: unauthenticated junk datagrams never fail an established socket driver" {
    const io = testing_io;
    var fixture: Fixture = undefined;
    try fixture.init_at(false, @intCast(io_time_ms(io)));
    defer fixture.deinit();
    const sockets = [3]std.Io.net.Socket{
        try bind_loopback(),
        try bind_loopback(),
        try bind_loopback(),
    };
    defer for (sockets) |socket| socket.close(io);
    var drivers: [2]SocketDriver = undefined;
    try bind_drivers(&fixture, sockets[0..2], &drivers);
    const timeout = seconds_from_now(5);
    try open_drivers(&fixture, &drivers, timeout);
    const junk = [_][]const u8{ "\xff", "\x16\xfe\xfd", "\x00\x01\x00\x00" };
    for ([_]u32{ 65535, std.math.maxInt(u32) - 2 }, [_]u32{ 65538, std.math.maxInt(u32) }) |
        before,
        after,
    | {
        drivers[0].ignored = before;
        for (junk) |bytes| try sockets[2].send(io, &sockets[0].address, bytes);
        for (0..16) |_| try drivers[0].advance(timeout);
        try std.testing.expect(drivers[0].ignored >= after);
    }
    try std.testing.expect(fixture.connections[0].opened());
    try fixture.connections[0].send("still open", @intCast(io_time_ms(io)));
    for (0..128) |_| {
        for (&drivers) |*driver| try driver.advance(timeout);
        const loan = try fixture.connections[1].next_message() orelse continue;
        try std.testing.expectEqualStrings("still open", loan.bytes);
        try fixture.connections[1].release(loan.token);
        return;
    }
    return error.TestMessageTimeout;
}

test "rtc connection: sends refused for lack of system buffers do not end the connection" {
    const io = testing_io;
    var fixture: Fixture = undefined;
    try fixture.init_at(false, @intCast(io_time_ms(io)));
    defer fixture.deinit();
    const sockets = [2]std.Io.net.Socket{ try bind_loopback(), try bind_loopback() };
    defer for (sockets) |socket| socket.close(io);
    var drivers: [2]SocketDriver = undefined;
    try bind_drivers(&fixture, &sockets, &drivers);
    var refusal: @import("../../io/testing.zig").SendRefusal = undefined;
    const refused_io = refusal.install(io, .{ .period = 5 });
    defer refusal.uninstall();
    for (&drivers) |*driver| driver.io = refused_io;
    const timeout = seconds_from_now(20);
    var sent = false;
    while (true) {
        for (&drivers) |*driver| try driver.advance(timeout);
        const loan = try fixture.connections[1].next_message();
        _ = try fixture.connections[0].next_message();
        if (loan) |message| {
            try std.testing.expectEqualStrings("still open", message.bytes);
            try std.testing.expect(refusal.refused_count() >= 2);
            return fixture.connections[1].release(message.token);
        }
        if (sent or !fixture.connections[0].opened()) continue;
        try fixture.connections[0].send("still open", @intCast(io_time_ms(io)));
        sent = true;
    }
}

test "rtc connection: real UDP socket driver authenticates and carries peer-wire bytes" {
    const io = testing_io;
    var fixture: Fixture = undefined;
    try fixture.init_at(false, @intCast(io_time_ms(io)));
    defer fixture.deinit();
    const sockets = [2]std.Io.net.Socket{ try bind_loopback(), try bind_loopback() };
    defer for (sockets) |socket| socket.close(io);
    var drivers: [2]SocketDriver = undefined;
    try bind_drivers(&fixture, &sockets, &drivers);
    const timeout = seconds_from_now(5);
    try open_drivers(&fixture, &drivers, timeout);
    const wire = @import("../../peer/handshake.zig");
    var encoded: [68]u8 = undefined;
    const identity: wire.Handshake = .{ .info_hash = @splat(91), .peer_id = @splat(92) };
    try fixture.connections[0].send(
        try wire.encode_handshake(identity, &encoded),
        @intCast(io_time_ms(io)),
    );
    for (0..128) |_| {
        for (&drivers) |*driver| try driver.advance(timeout);
        const loan = try fixture.connections[1].next_message() orelse continue;
        _ = try wire.decode_handshake(loan.bytes, .{
            .info_hash = identity.info_hash,
            .peer_id = identity.peer_id,
        });
        try fixture.connections[1].release(loan.token);
        return;
    }
    return error.TestHandshakeTimeout;
}

fn io_time_ms(io: std.Io) i64 {
    return @intCast(std.Io.Clock.awake.now(io).toMilliseconds());
}

test "rtc connection: stream reader preserves fragments and reports truncated EOF" {
    var fixture: Fixture = undefined;
    try fixture.init(false);
    defer fixture.deinit();
    try fixture.connect();
    try fixture.connections[0].send("abcdef", fixture.now_ms);
    for (0..10) |_| try fixture.pump();
    try fixture.connections[0].send("gh", fixture.now_ms);
    for (0..10) |_| try fixture.pump();
    const Driver = struct {
        fn progress(_: *anyopaque, _: std.Io.Timeout) !void {
            return error.EndOfStream;
        }
    };
    const timeout: std.Io.Timeout = .{ .deadline = .{
        .clock = .awake,
        .raw = std.Io.Clock.awake.now(testing_io).addDuration(.fromSeconds(1)),
    } };
    var stream: @import("stream.zig").Stream = .{
        .connection = &fixture.connections[1],
        .io = testing_io,
        .driver = .{ .context = &fixture, .progress = Driver.progress },
        .timeout = .none,
    };
    try stream.set_timeout(timeout);
    var first: [2]u8 = undefined;
    try stream.reader.readSliceAll(&first);
    try std.testing.expectEqualStrings("ab", &first);
    try std.testing.expectError(error.RtcDeadlineRequired, stream.set_timeout(.{
        .duration = .{ .clock = .awake, .raw = .fromSeconds(1) },
    }));
    try std.testing.expectError(error.RtcClockUnsupported, stream.set_timeout(.{
        .deadline = .{ .clock = .real, .raw = .fromNanoseconds(0) },
    }));
    try std.testing.expectEqual(
        timeout.deadline.raw.nanoseconds,
        stream.timeout.deadline.raw.nanoseconds,
    );
    try stream.set_timeout(.{ .deadline = .{ .clock = .awake, .raw = .fromNanoseconds(0) } });
    try std.testing.expectError(error.Timeout, stream.read_some(&first));
    try stream.set_timeout(timeout);
    try std.testing.expectError(
        error.RtcAliasedBuffer,
        stream.read_some(std.mem.asBytes(fixture.workspaces[1])),
    );
    var remaining: [7]u8 = undefined;
    try std.testing.expectError(error.TruncatedFrame, stream.read_all(&remaining));
    try std.testing.expectEqualStrings("cdefgh", remaining[0..6]);
    try std.testing.expectEqual(@as(usize, 0), try stream.read_some(&first));
    stream.cancel();
    try std.testing.expectError(error.RtcCanceled, stream.read_some(&first));
}

pub const Connection = struct {
    workspace: *Workspace,
    transport: rtc.Transport,
    options: Options,
    association: ?sctp.establish.Handshake = null,
    receiver: ?sctp.receive.Receiver = null,
    sender: ?sctp.send.Sender = null,
    channel: ?sctp.channel.Channel = null,
    failure: ?anyerror = null,
    control: [control_bytes_max]u8 = undefined,
    control_len: u16 = 0,
    control_kind: u8 = 0,

    pub fn init(workspace: *Workspace, options: Options) !Connection {
        if (options.message_bytes_max == 0 or
            options.message_bytes_max > sctp.send.message_bytes_max)
            return error.RtcInvalidMessageLimit;
        if (options.association.reconfiguration) return error.RtcResetUnsupported;
        if (options.association.receiver_window_bytes != sctp.receive.window_bytes)
            return error.RtcReceiveWindowMismatch;
        if (options.association.mtu_bytes != 1160) return error.RtcSctpMtuUnsupported;
        _ = try sctp.establish.Handshake.init(options.association);
        return .{
            .workspace = workspace,
            .transport = try rtc.Transport.init(&workspace.dtls, options.transport),
            .options = options,
        };
    }

    pub fn init_sdp(workspace: *Workspace, options: Options, descriptions: struct {
        local: *const sdp.Description,
        remote: *const sdp.Description,
        local_offer: bool,
    }) !Connection {
        const local = descriptions.local;
        const remote = descriptions.remote;
        const offer = if (descriptions.local_offer) local else remote;
        const answer = if (descriptions.local_offer) remote else local;
        try sdp.validate_answer(offer, answer);
        if (local.ice_lite) return error.RtcLocalIceLiteUnsupported;
        if (!std.mem.eql(
            u8,
            &local.fingerprint.hash,
            &options.transport.dtls.identity.fingerprint.hash,
        ))
            return error.RtcLocalFingerprintMismatch;
        var configured = options;
        configured.transport.ice.local = local.credentials;
        configured.transport.ice.remote = remote.credentials;
        configured.transport.ice.role = if (descriptions.local_offer or remote.ice_lite)
            .controlling
        else
            .controlled;
        configured.transport.dtls.trusted_peer = remote.fingerprint;
        configured.transport.dtls_role = if (answer.setup == .active)
            (if (descriptions.local_offer) .server else .client)
        else
            (if (descriptions.local_offer) .client else .server);
        if (configured.transport.dtls_role == .client)
            configured.transport.server_cookie_key = null;
        configured.association.local_port = local.sctp_port;
        configured.association.remote_port = remote.sctp_port;
        configured.message_bytes_max = remote.send_limit(options.message_bytes_max);
        var result = try init(workspace, configured);
        errdefer result.cancel();
        try add_locals(&result.transport, local);
        var admitted: u8 = 0;
        var unsupported: ?anyerror = null;
        for (0..remote.candidate_count) |index| {
            const candidate = remote.ice_candidate(@intCast(index)) catch |err| {
                switch (err) {
                    error.SdpAddressResolutionRequired,
                    error.SdpCandidateTransportUnsupported,
                    error.SdpCandidateComponentUnsupported,
                    error.SdpCandidateKindUnsupported,
                    => {
                        unsupported = unsupported orelse err;
                        continue;
                    },
                    else => return err,
                }
            };
            _ = try result.transport.add_remote(candidate);
            admitted += 1;
        }
        if (admitted == 0) return unsupported orelse error.SdpNoCandidates;
        return result;
    }

    pub fn poll(self: *Connection, now_ms: u64, output: []u8) !?rtc.Datagram {
        try self.check_open();
        try self.check_buffer(output);
        if (output.len < datagram_bytes_max) return error.BufferTooSmall;
        const action = self.transport.poll(now_ms, output) catch |err| return self.fail(err);
        if (action) |value| return value;
        if (!self.transport.connected(now_ms)) return null;
        try self.start_association(now_ms);
        const bytes = (self.poll_association(now_ms) catch |err| return self.fail(err)) orelse
            return null;
        return self.transport.write_application(.{
            .bytes = bytes,
            .now_ms = now_ms,
        }, output) catch |err| return self.fail(err);
    }

    pub fn receive(self: *Connection, input: rtc.Input) !void {
        try self.check_open();
        try self.check_buffer(input.bytes);
        if (input.bytes.len == 0) return error.RtcEmptyDatagram;
        if (input.bytes.len > 65507) return error.RtcDatagramTooLarge;
        var offset: usize = 0;
        for (0..32) |_| {
            if (offset == input.bytes.len) return;
            const feed = self.transport.receive(.{
                .local_socket = input.local_socket,
                .from = input.from,
                .bytes = input.bytes[offset..],
                .now_ms = input.now_ms,
            }) catch |err| {
                if (self.transport.failure != null) return self.fail(err);
                return err;
            };
            if (feed.consumed == 0 or feed.consumed > input.bytes.len - offset)
                return self.fail(error.RtcInvalidConsumption);
            offset += feed.consumed;
            if (feed.application) |bytes| {
                self.receive_application(bytes, input.now_ms) catch |err| {
                    return self.fail(err);
                };
                self.transport.release() catch |err| return self.fail(err);
            }
            if (self.transport.closed) return self.fail(error.RtcClosed);
        }
        if (offset != input.bytes.len) return self.fail(error.RtcRecordsFull);
    }

    pub fn send(self: *Connection, bytes: []const u8, now_ms: u64) !void {
        try self.check_open();
        if (bytes.len > self.options.message_bytes_max) return error.RtcMessageTooLarge;
        try self.check_buffer(bytes);
        if (!self.opened()) return error.RtcChannelNotOpen;
        self.sender.?.enqueue(try self.channel.?.user_message(.{
            .bytes = bytes,
            .kind = .binary,
        }), now_ms) catch |err| {
            if (self.sender.?.failure != null) return self.fail(err);
            return err;
        };
    }

    pub fn next_message(self: *Connection) !?Borrow {
        try self.check_open();
        const receiver = if (self.receiver) |*value| value else return null;
        for (0..sctp.receive.messages_max) |_| {
            const loan = try receiver.next_message() orelse return null;
            const event = self.channel.?.receive(.{
                .bytes = loan.bytes,
                .stream = loan.stream,
                .ppid = loan.ppid,
                .unordered = loan.unordered,
            }) catch |err| return self.fail(err);
            switch (event) {
                .none => {},
                .opened => |value| {
                    if (value.channel_type != .reliable or value.protocol.len != 0)
                        return self.fail(error.RtcChannelUnsupported);
                },
                .data => |value| {
                    if (value.kind != .binary) return self.fail(error.RtcBinaryRequired);
                    return .{ .bytes = value.bytes, .token = loan.token };
                },
            }
            try receiver.release(loan.token);
        }
        return null;
    }

    pub fn release(self: *Connection, token: u64) !void {
        try self.check_open();
        const receiver = if (self.receiver) |*value| value else return error.RtcNoBorrow;
        try receiver.release(token);
    }

    pub fn opened(self: *const Connection) bool {
        if (self.failure != null) return false;
        const channel = self.channel orelse return false;
        return channel.phase == .open;
    }

    pub fn cancel(self: *Connection) void {
        self.stop(error.RtcCanceled);
    }

    fn add_locals(transport: *rtc.Transport, local: *const sdp.Description) !void {
        var host: ?u8 = null;
        for (0..local.candidate_count) |index| {
            var candidate = try local.ice_candidate(@intCast(index));
            switch (candidate.kind) {
                .host, .relay => {},
                .server_reflexive => candidate.base = host orelse return error.RtcLocalBaseMissing,
                .peer_reflexive => return error.RtcLocalCandidateUnsupported,
            }
            const slot = try transport.add_local(candidate);
            if (candidate.kind == .host and host == null) host = slot;
        }
    }

    fn start_association(self: *Connection, now_ms: u64) !void {
        if (self.association != null) return;
        var options = self.options.association;
        options.now_ms = now_ms;
        self.association = try sctp.establish.Handshake.init(options);
    }

    fn start_channel(self: *Connection, now_ms: u64) !void {
        if (self.channel != null) return;
        const state = self.association.?.negotiated orelse return;
        self.receiver = try sctp.receive.Receiver.init(&self.workspace.receive, .{
            .initial_tsn = state.remote_tsn,
            .streams = state.inbound_streams,
        });
        self.sender = try sctp.send.Sender.init(&self.workspace.send, .{
            .initial_tsn = state.local_tsn,
            .streams = state.outbound_streams,
            .receiver_window_bytes = state.remote_window_bytes,
            .now_ms = now_ms,
        });
        const client = self.options.transport.dtls_role == .client;
        self.channel = try sctp.channel.Channel.init(.{
            .role = if (client) .client else .server,
            .inbound_streams = state.inbound_streams,
            .outbound_streams = state.outbound_streams,
        });
        if (self.options.open_channel) try self.channel.?.open(if (client) 0 else 1, .{
            .channel_type = .reliable,
            .priority = 256,
            .reliability_parameter = 0,
            .label = "webtorrent",
            .protocol = "",
        });
    }

    fn poll_association(self: *Connection, now_ms: u64) !?[]const u8 {
        if (try self.association.?.poll(now_ms, &self.workspace.packet)) |bytes| return bytes;
        if (self.association.?.phase != .established) return null;
        try self.start_channel(now_ms);
        if (try self.receiver.?.sack(&self.workspace.chunk)) |chunk| return try self.encode(chunk);
        if (try self.poll_control()) |bytes| return bytes;
        if (self.sender.?.available()) {
            if (self.channel.?.next_control()) |message| {
                try self.sender.?.enqueue(message, now_ms);
                try self.channel.?.admit_control();
            }
        }
        const chunk = try self.sender.?.poll(now_ms, &self.workspace.chunk) orelse return null;
        return try self.encode(chunk);
    }

    fn receive_application(self: *Connection, bytes: []const u8, now_ms: u64) !void {
        try self.start_association(now_ms);
        const feed = self.association.?.receive(.{
            .bytes = bytes,
            .now_ms = now_ms,
        }, &self.workspace.indices) catch |err| {
            const echoed = self.association.?.phase == .cookie_echoed;
            if (err == error.SctpNotEstablished and echoed) return;
            return err;
        };
        if (self.association.?.phase == .established) try self.start_channel(now_ms);
        const message = feed.remaining orelse return;
        for (message.chunks) |chunk| {
            if (try self.receive_chunk(message.value(chunk), now_ms) == .stop) return;
        }
    }

    fn receive_chunk(self: *Connection, value: sctp.packet.Input, now_ms: u64) !ChunkOutcome {
        switch (value.kind) {
            0 => {
                if (try self.receiver.?.receive(try sctp.chunks.decode_data(value)) ==
                    .invalid_stream) return error.RtcInvalidStream;
            },
            3 => _ = try self.sender.?.acknowledge(.{ .chunk = value, .now_ms = now_ms }),
            4 => self.queue_control(5, value.value),
            5, 9 => {},
            7, 8, 14, 130 => return error.RtcClosed,
            else => {
                const action = sctp.packet.chunk_action(value.kind);
                if (action == .stop_report or action == .skip_report)
                    self.queue_unrecognized(value);
                if (action == .stop or action == .stop_report) return .stop;
            },
        }
        return .next;
    }

    fn queue_control(self: *Connection, kind: u8, bytes: []const u8) void {
        if (bytes.len > self.control.len) return;
        @memcpy(self.control[0..bytes.len], bytes);
        self.control_kind = kind;
        self.control_len = @intCast(bytes.len);
    }

    fn queue_unrecognized(self: *Connection, value: sctp.packet.Input) void {
        const chunk_bytes = 4 + value.value.len;
        if (self.control_len != 0 or 4 + chunk_bytes > self.control.len) return;
        const cause = self.control[0 .. 4 + chunk_bytes];
        std.mem.writeInt(u16, cause[0..2], 6, .big);
        std.mem.writeInt(u16, cause[2..4], @intCast(4 + chunk_bytes), .big);
        cause[4] = value.kind;
        cause[5] = value.flags;
        std.mem.writeInt(u16, cause[6..8], @intCast(chunk_bytes), .big);
        @memcpy(cause[8..][0..value.value.len], value.value);
        self.control_kind = 9;
        self.control_len = @intCast(cause.len);
    }

    fn poll_control(self: *Connection) !?[]const u8 {
        if (self.control_len == 0) return null;
        const bytes = try self.encode(.{
            .kind = self.control_kind,
            .value = self.control[0..self.control_len],
        });
        self.control_len = 0;
        return bytes;
    }

    fn encode(self: *Connection, chunk: sctp.packet.Input) ![]const u8 {
        const state = self.association.?.negotiated orelse return error.SctpNotEstablished;
        return sctp.packet.encode(.{
            .header = .{
                .source_port = state.local_port,
                .destination_port = state.remote_port,
                .verification_tag = state.remote_tag,
            },
            .chunks = &.{chunk},
        }, &self.workspace.packet);
    }

    fn check_open(self: *const Connection) !void {
        if (self.failure) |failure| return failure;
    }

    fn check_buffer(self: *const Connection, bytes: []const u8) !void {
        if (keys.overlap(bytes, std.mem.asBytes(self)) or
            keys.overlap(bytes, std.mem.asBytes(self.workspace))) return error.RtcAliasedBuffer;
    }

    fn fail(self: *Connection, failure: anyerror) anyerror {
        self.stop(failure);
        return self.failure.?;
    }

    fn stop(self: *Connection, failure: anyerror) void {
        if (self.failure != null) return;
        self.failure = failure;
        if (self.channel) |*channel| channel.cancel();
        if (self.sender) |*sender| sender.cancel();
        if (self.receiver) |*receiver| receiver.cancel();
        if (self.association) |*association| association.cancel();
        self.transport.cancel();
        std.crypto.secureZero(u8, &self.options.association.authentication.key);
        std.crypto.secureZero(u8, &self.options.association.authentication.binding);
        std.crypto.secureZero(u8, &self.options.transport.dtls.random);
        std.crypto.secureZero(u8, &self.options.transport.dtls.ephemeral_seed);
        if (self.options.transport.server_cookie_key) |*key| std.crypto.secureZero(u8, key);
        std.crypto.secureZero(u8, std.mem.asBytes(&self.options.transport.ice.local));
        std.crypto.secureZero(u8, std.mem.asBytes(&self.options.transport.ice.remote));
    }
};
