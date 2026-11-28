const std = @import("std");
const mse = @import("net/mse/root.zig");
const tcp = @import("net/tcp.zig");
const tcp_peer = @import("net/tcp_peer.zig");
const listener_module = @import("session/incoming_listener.zig");
const utp = @import("net/utp/stream.zig");
const Io = std.Io;
const payload_bytes_max = 65536;
const block_bytes_max = 16384;

pub fn main(init: std.process.Init) u8 {
    execute(init) catch |err| {
        var buffer: [256]u8 = undefined;
        var output = Io.File.stderr().writer(init.io, &buffer);
        output.interface.print(
            "{{\"verdict\":\"failed\",\"error\":\"{s}\"}}\n",
            .{@errorName(err)},
        ) catch return 1;
        output.interface.flush() catch return 1;
        return 1;
    };
    return 0;
}

fn execute(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 6 and args.len != 7) return error.ExpectedRoleAddressInfohashPayloadDirection;
    const transport = if (args.len == 7) args[6] else "tcp";
    const over_utp = std.mem.eql(u8, transport, "utp");
    if (!over_utp and !std.mem.eql(u8, transport, "tcp")) return error.InvalidTransport;
    const initiator = std.mem.eql(u8, args[1], "dial");
    if (!initiator and !std.mem.eql(u8, args[1], "accept")) return error.InvalidRole;
    const seeding = std.mem.eql(u8, args[5], "seed");
    if (!seeding and !std.mem.eql(u8, args[5], "download")) return error.InvalidDirection;
    var infohash: [20]u8 = undefined;
    if ((try std.fmt.hexToBytes(&infohash, args[3])).len != 20) return error.InvalidInfohash;
    var payload_buffer: [payload_bytes_max]u8 = undefined;
    const payload = try load(init.io, args[4], &payload_buffer);
    if (payload.len == 0) return error.EmptyPayload;
    const address = try Io.net.IpAddress.parseLiteral(args[2]);
    if (address != .ip4 or !std.mem.eql(u8, &address.ip4.bytes, &.{ 127, 0, 0, 1 }))
        return error.LoopbackRequired;
    const timeout: Io.Timeout = .{ .deadline = .{
        .clock = .awake,
        .raw = Io.Clock.awake.now(init.io).addDuration(.fromSeconds(30)),
    } };
    const role: Role = .{ .infohash = infohash, .payload = payload, .seeding = seeding };
    if (over_utp) {
        if (initiator) return dial_utp(init.io, address, timeout, role);
        return accept_utp(init.io, address, timeout, role);
    }
    if (initiator) return dial(init.io, address, timeout, role);
    return accept(init.io, address, timeout, role);
}

const Role = struct { infohash: [20]u8, payload: []const u8, seeding: bool };
const settings: mse.policy.Settings = .{
    .out_policy = .forced,
    .in_policy = .forced,
    .allowed_level = .rc4,
    .prefer_rc4 = true,
};

fn dial(io: Io, address: Io.net.IpAddress, timeout: Io.Timeout, role: Role) !void {
    var state: mse.duplex.Duplex = undefined;
    var connection = try tcp_peer.Connection.open(io, .{
        .address = address,
        .timeout = timeout,
        .encryption = .{ .settings = settings, .info_hash = role.infohash, .state = &state },
    });
    defer connection.close(io);
    const encryption = connection.channel_encryption() orelse return error.ExpectedEncryption;
    if (encryption.mode != .rc4) return error.ExpectedRc4;
    const channel = probe_channel(io, connection.stream, timeout, encryption);
    _ = try channel.exchange_handshake_features(.{
        .info_hash = role.infohash,
        .peer_id = local_peer_id,
    });
    try transfer(io, channel, role, true);
}

fn accept(io: Io, address: Io.net.IpAddress, timeout: Io.Timeout, role: Role) !void {
    var listener: listener_module.Listener = .{};
    const status = try listener.start(io, .{
        .address = address,
        .handshake_timeout_ms = 30000,
        .encryption = settings,
    });
    defer listener.stop(io);
    const route = try listener.acquire(io, .{ .handle = 1, .hashes = &.{role.infohash} });
    defer listener.release(io, route.ticket);
    var buffer: [128]u8 = undefined;
    var output = Io.File.stdout().writer(io, &buffer);
    try output.interface.print(
        "{{\"event\":\"listening\",\"port\":{d}}}\n",
        .{status.address.?.getPort()},
    );
    try output.interface.flush();
    var accepted = try wait_accepted(io, route, timeout);
    defer accepted.close(io);
    const encryption = accepted.channel_encryption() orelse return error.ExpectedEncryption;
    if (encryption.mode != .rc4) return error.ExpectedRc4;
    var channel = probe_channel(io, accepted.stream, timeout, encryption);
    channel.handshake_prefix = accepted.prefix;
    _ = try channel.accept_handshake(.{
        .info_hash = role.infohash,
        .peer_id = local_peer_id,
    }, null);
    try transfer(io, channel, role, false);
}

var utp_workspace: utp.Workspace = undefined;
const utp_timeout_ms = 30000;
const utp_settle_ms = 500;

fn dial_utp(io: Io, address: Io.net.IpAddress, timeout: Io.Timeout, role: Role) !void {
    var state: mse.duplex.Duplex = undefined;
    var link = try tcp_peer.connect_secure_utp(io, .{
        .stream = .{ .address = address, .timeout_ms = utp_timeout_ms },
        .workspace = &utp_workspace,
        .encryption = .{ .settings = settings, .info_hash = role.infohash, .state = &state },
        .timeout = timeout,
    });
    defer link.deinit();
    const encryption = link.encryption orelse return error.ExpectedEncryption;
    if (encryption.mode != .rc4) return error.ExpectedRc4;
    const channel = utp_channel(&link.stream, timeout, encryption);
    _ = try channel.exchange_handshake_features(.{
        .info_hash = role.infohash,
        .peer_id = local_peer_id,
    });
    try transfer_utp(io, channel, &link.stream, role, true);
}

fn accept_utp(io: Io, address: Io.net.IpAddress, timeout: Io.Timeout, role: Role) !void {
    var listener = try utp.Listener.init(io, .{ .address = address, .timeout_ms = utp_timeout_ms });
    defer listener.deinit();
    var buffer: [128]u8 = undefined;
    var output = Io.File.stdout().writer(io, &buffer);
    try output.interface.print(
        "{{\"event\":\"listening\",\"port\":{d}}}\n",
        .{listener.address.getPort()},
    );
    try output.interface.flush();
    var stream = try listener.accept(&utp_workspace);
    defer stream.deinit();
    var state: mse.duplex.Duplex = undefined;
    const incoming = try tcp_peer.accept_incoming_utp(io, &stream, .{
        .settings = settings,
        .info_hashes = &.{role.infohash},
        .state = &state,
        .timeout = timeout,
    });
    const encryption = incoming.encryption orelse return error.ExpectedEncryption;
    defer encryption.clear();
    if (encryption.mode != .rc4) return error.ExpectedRc4;
    var channel = utp_channel(&stream, timeout, encryption);
    channel.handshake_prefix = incoming.prefix;
    _ = try channel.accept_handshake(.{
        .info_hash = role.infohash,
        .peer_id = local_peer_id,
    }, null);
    try transfer_utp(io, channel, &stream, role, false);
}

fn utp_channel(
    stream: *utp.Stream,
    timeout: Io.Timeout,
    encryption: *mse.duplex.Duplex,
) tcp.Channel {
    return .{
        .utp = stream,
        .utp_timeout = timeout,
        .frame = &.{},
        .layout = .{ .piece_count = 0, .piece_length_bytes = 1, .last_piece_length_bytes = 0 },
        .encryption = encryption,
    };
}

fn transfer_utp(
    io: Io,
    channel: tcp.Channel,
    stream: *utp.Stream,
    role: Role,
    initiator: bool,
) !void {
    if (role.seeding) try upload(channel, role.payload) else try download(channel, role.payload);
    try settle_utp(io, stream);
    try report(io, role.payload, initiator, role.seeding);
}

fn settle_utp(io: Io, stream: *utp.Stream) !void {
    const settle_finish_us = try utp.execution_finish(io, utp_settle_ms);
    var sink: [block_bytes_max]u8 = undefined;
    while (true) {
        const count = stream.read_some(&sink, settle_finish_us) catch break;
        if (count == 0) break;
    }
    const close_finish_us = try utp.execution_finish(io, utp_settle_ms * 4);
    stream.finish_or_abort(close_finish_us) catch {};
}

fn wait_accepted(
    io: Io,
    route: listener_module.Route,
    timeout: Io.Timeout,
) !@import("session/incoming_tcp.zig").Accepted {
    const finish = timeout.deadline.raw.nanoseconds;
    while (Io.Clock.awake.now(io).nanoseconds < finish) {
        if (try route.queue.take(io, route.ticket)) |accepted| return accepted;
        try io.sleep(.fromMilliseconds(5), .awake);
    }
    return error.Timeout;
}

const local_peer_id = "-ZM0001-000000000000".*;

fn probe_channel(
    io: Io,
    stream: Io.net.Stream,
    timeout: Io.Timeout,
    encryption: *mse.duplex.Duplex,
) tcp.Channel {
    return .{
        .network = .{ .io = io, .stream = stream, .timeout = timeout },
        .frame = &.{},
        .layout = .{ .piece_count = 0, .piece_length_bytes = 1, .last_piece_length_bytes = 0 },
        .encryption = encryption,
    };
}

fn transfer(io: Io, channel: tcp.Channel, role: Role, initiator: bool) !void {
    if (role.seeding) try upload(channel, role.payload) else try download(channel, role.payload);
    try io.sleep(.fromMilliseconds(250), .awake);
    try report(io, role.payload, initiator, role.seeding);
}

const Frame = struct { id: ?u8, bytes: []const u8 };

fn read_frame(stream: tcp.Channel, buffer: []u8) !Frame {
    var prefix: [4]u8 = undefined;
    try stream.read_all(&prefix);
    const length = std.mem.readInt(u32, &prefix, .big);
    if (length > buffer.len) return error.FrameTooLarge;
    if (length == 0) return .{ .id = null, .bytes = &.{} };
    try stream.read_all(buffer[0..length]);
    return .{ .id = buffer[0], .bytes = buffer[1..length] };
}

fn upload(stream: tcp.Channel, payload: []const u8) !void {
    try stream.write_all(&.{ 0, 0, 0, 2, 5, 0x80 });
    var frame_buffer: [block_bytes_max + 9]u8 = undefined;
    var completed: [4]bool = @splat(false);
    const blocks_len = (payload.len + block_bytes_max - 1) / block_bytes_max;
    var interested = false;
    for (0..1024) |_| {
        const frame = try read_frame(stream, &frame_buffer);
        const id = frame.id orelse continue;
        switch (id) {
            2 => {
                if (frame.bytes.len != 0) return error.InvalidInterested;
                interested = true;
                try stream.write_all(&.{ 0, 0, 0, 1, 1 });
            },
            6 => {
                if (!interested or frame.bytes.len != 12) return error.InvalidRequest;
                const piece = std.mem.readInt(u32, frame.bytes[0..4], .big);
                const offset = std.mem.readInt(u32, frame.bytes[4..8], .big);
                const count = std.mem.readInt(u32, frame.bytes[8..12], .big);
                if (piece != 0 or offset >= payload.len or offset % block_bytes_max != 0)
                    return error.InvalidRequest;
                if (count != @min(block_bytes_max, payload.len - offset))
                    return error.InvalidRequest;
                var header: [13]u8 = undefined;
                std.mem.writeInt(u32, header[0..4], count + 9, .big);
                header[4] = 7;
                std.mem.writeInt(u32, header[5..9], 0, .big);
                std.mem.writeInt(u32, header[9..13], offset, .big);
                try stream.write_all(&header);
                try stream.write_all(payload[offset..][0..count]);
                completed[offset / block_bytes_max] = true;
            },
            3, 4 => {
                if (id == 3 and frame.bytes.len != 0) return error.InvalidNotInterested;
                if (id == 4 and (frame.bytes.len != 4 or
                    std.mem.readInt(u32, frame.bytes[0..4], .big) != 0))
                    return error.InvalidHave;
                if (std.mem.allEqual(bool, completed[0..blocks_len], true)) return;
            },
            else => {},
        }
    }
    return error.FrameBudgetExceeded;
}

fn download(stream: tcp.Channel, payload: []const u8) !void {
    try stream.write_all(&.{ 0, 0, 0, 2, 5, 0 });
    try stream.write_all(&.{ 0, 0, 0, 1, 2 });
    var frame_buffer: [block_bytes_max + 9]u8 = undefined;
    var offset: usize = 0;
    var pending: usize = 0;
    var choked = true;
    for (0..1024) |_| {
        const frame = try read_frame(stream, &frame_buffer);
        const id = frame.id orelse continue;
        switch (id) {
            0 => choked = true,
            1 => choked = false,
            7 => {
                if (pending == 0 or frame.bytes.len != pending + 8) return error.UnexpectedPiece;
                if (std.mem.readInt(u32, frame.bytes[0..4], .big) != 0 or
                    std.mem.readInt(u32, frame.bytes[4..8], .big) != offset)
                    return error.UnexpectedPiece;
                if (!std.mem.eql(u8, frame.bytes[8..], payload[offset..][0..pending]))
                    return error.PayloadMismatch;
                offset += pending;
                pending = 0;
                if (offset == payload.len) {
                    try stream.write_all(&.{ 0, 0, 0, 5, 4, 0, 0, 0, 0 });
                    try stream.write_all(&.{ 0, 0, 0, 1, 3 });
                    return;
                }
            },
            else => {},
        }
        if (!choked and pending == 0) {
            pending = @min(block_bytes_max, payload.len - offset);
            var request: [17]u8 = .{ 0, 0, 0, 13, 6, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 };
            std.mem.writeInt(u32, request[9..13], @intCast(offset), .big);
            std.mem.writeInt(u32, request[13..17], @intCast(pending), .big);
            try stream.write_all(&request);
        }
    }
    return error.FrameBudgetExceeded;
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
    return error.PayloadTooLarge;
}

fn report(io: Io, payload: []const u8, initiator: bool, seeding: bool) !void {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(payload, &digest, .{});
    var buffer: [512]u8 = undefined;
    var output = Io.File.stdout().writer(io, &buffer);
    try output.interface.print(
        "{{\"verdict\":\"passed\",\"rc4\":true,\"initiator\":{}," ++
            "\"seeding\":{},\"bytes\":{d},\"sha256\":\"{x}\"}}\n",
        .{ initiator, seeding, payload.len, &digest },
    );
    try output.interface.flush();
}
