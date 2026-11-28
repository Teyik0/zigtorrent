const std = @import("std");
const in_place = @import("io/in_place.zig");
const ssl_torrents = @import("session/ssl_torrents.zig");
const tcp = @import("net/tcp.zig");
const tcp_deadline = @import("net/tcp_deadline.zig");
const tcp_listener = @import("net/tcp_listener.zig");
const Io = std.Io;

const payload_bytes_max = 65536;
const block_bytes_max = 16384;
const pem_bytes_max = 16384;
const local_peer_id = "-ZS0001-000000000000".*;

const Role = struct {
    info_hash: [20]u8,
    alias: ?[20]u8,
    payload: []const u8,
    seeding: bool,
};

const Texts = struct {
    root: []const u8,
    certificate: []const u8,
    key: []const u8,
    name: []const u8,
};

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
    const allocator = init.arena.allocator();
    const args = try init.minimal.args.toSlice(allocator);
    if (args.len != 10) return error.ExpectedRoleAddressHashRootCertKeyNamePayloadDirection;
    const dialing = std.mem.eql(u8, args[1], "dial");
    if (!dialing and !std.mem.eql(u8, args[1], "accept")) return error.InvalidRole;
    const seeding = std.mem.eql(u8, args[9], "seed");
    if (!seeding and !std.mem.eql(u8, args[9], "download")) return error.InvalidDirection;
    const hashes = try parse_hashes(args[3]);
    const address = try Io.net.IpAddress.parseLiteral(args[2]);
    if (address != .ip4 or !std.mem.eql(u8, &address.ip4.bytes, &.{ 127, 0, 0, 1 }))
        return error.LoopbackRequired;
    const texts: Texts = .{
        .root = try load(init.io, args[4], try allocator.alloc(u8, pem_bytes_max)),
        .certificate = try load(init.io, args[5], try allocator.alloc(u8, pem_bytes_max)),
        .key = try load(init.io, args[6], try allocator.alloc(u8, pem_bytes_max)),
        .name = args[7],
    };
    const payload = try load(init.io, args[8], try allocator.alloc(u8, payload_bytes_max));
    if (payload.len == 0) return error.EmptyPayload;
    const service = try allocator.create(ssl_torrents.Service);
    in_place.assign_defaults(ssl_torrents.Service, service);
    defer service.stop(init.io);
    try service.set_certificate(init.io, .{
        .info_hash = hashes.info_hash,
        .alias = hashes.alias,
        .torrent_ssl_cert_pem = texts.root,
        .name = texts.name,
        .cert_pem = texts.certificate,
        .key_pem = texts.key,
    });
    const role: Role = .{
        .info_hash = hashes.info_hash,
        .alias = hashes.alias,
        .payload = payload,
        .seeding = seeding,
    };
    const timeout: Io.Timeout = .{ .deadline = .{
        .clock = .awake,
        .raw = Io.Clock.awake.now(init.io).addDuration(.fromSeconds(40)),
    } };
    if (dialing) return dial(init.io, service, address, timeout, role);
    return accept(init.io, service, address, timeout, role);
}

const Hashes = struct { info_hash: [20]u8, alias: ?[20]u8 };

fn parse_hashes(text: []const u8) !Hashes {
    var result: Hashes = .{ .info_hash = undefined, .alias = null };
    const separator = std.mem.indexOfScalar(u8, text, ':') orelse text.len;
    if (separator != 40) return error.InvalidInfohash;
    _ = try std.fmt.hexToBytes(&result.info_hash, text[0..40]);
    if (separator == text.len) return result;
    if (text.len != 81) return error.InvalidInfohash;
    var alias: [20]u8 = undefined;
    _ = try std.fmt.hexToBytes(&alias, text[41..]);
    result.alias = alias;
    return result;
}

fn dial(
    io: Io,
    service: *ssl_torrents.Service,
    address: Io.net.IpAddress,
    timeout: Io.Timeout,
    role: Role,
) !void {
    const relay = try service.outgoing(io, role.info_hash, address, timeout);
    const stream = try tcp_deadline.connect(io, relay, timeout);
    defer stream.close(io);
    const channel = probe_channel(io, stream, timeout);
    _ = try channel.exchange_handshake_features(.{
        .info_hash = role.info_hash,
        .peer_id = local_peer_id,
    });
    try transfer(io, service, channel, role, true);
}

fn accept(
    io: Io,
    service: *ssl_torrents.Service,
    address: Io.net.IpAddress,
    timeout: Io.Timeout,
    role: Role,
) !void {
    var target = try tcp_listener.listen(io, .{ .address = .{ .ip4 = .loopback(0) } });
    defer target.deinit(io);
    const status = try service.start(io, .{
        .listen_address = address,
        .incoming_target = target.socket.address,
        .handshake_timeout_ms = 40000,
    });
    var buffer: [128]u8 = undefined;
    var output = Io.File.stdout().writer(io, &buffer);
    try output.interface.print(
        "{{\"event\":\"listening\",\"port\":{d}}}\n",
        .{status.address.?.getPort()},
    );
    try output.interface.flush();
    const stream = try tcp_deadline.accept(io, &target, timeout);
    defer stream.close(io);
    const channel = probe_channel(io, stream, timeout);
    _ = try channel.accept_handshake(.{
        .info_hash = role.info_hash,
        .peer_id = local_peer_id,
    }, role.alias);
    try transfer(io, service, channel, role, false);
}

fn probe_channel(io: Io, stream: Io.net.Stream, timeout: Io.Timeout) tcp.Channel {
    return .{
        .network = .{ .io = io, .stream = stream, .timeout = timeout },
        .frame = &.{},
        .layout = .{ .piece_count = 0, .piece_length_bytes = 1, .last_piece_length_bytes = 0 },
    };
}

fn transfer(
    io: Io,
    service: *ssl_torrents.Service,
    channel: tcp.Channel,
    role: Role,
    initiator: bool,
) !void {
    if (role.seeding) try upload(channel, role.payload) else try download(channel, role.payload);
    try io.sleep(.fromMilliseconds(250), .awake);
    const relays = service.snapshot(io).relays;
    if (relays.started == 0) return error.ExpectedTlsRelay;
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
                interested = true;
                try stream.write_all(&.{ 0, 0, 0, 1, 1 });
            },
            6 => {
                if (!interested or frame.bytes.len != 12) return error.InvalidRequest;
                try serve_block(stream, payload, frame.bytes);
                const offset = std.mem.readInt(u32, frame.bytes[4..8], .big);
                completed[offset / block_bytes_max] = true;
            },
            4 => if (std.mem.allEqual(bool, completed[0..blocks_len], true)) return,
            3 => if (std.mem.allEqual(bool, completed[0..blocks_len], true)) return,
            else => {},
        }
    }
    return error.FrameBudgetExceeded;
}

fn serve_block(stream: tcp.Channel, payload: []const u8, request: []const u8) !void {
    const piece = std.mem.readInt(u32, request[0..4], .big);
    const offset = std.mem.readInt(u32, request[4..8], .big);
    const count = std.mem.readInt(u32, request[8..12], .big);
    if (piece != 0 or offset >= payload.len or offset % block_bytes_max != 0)
        return error.InvalidRequest;
    if (count != @min(block_bytes_max, payload.len - offset)) return error.InvalidRequest;
    var header: [13]u8 = undefined;
    std.mem.writeInt(u32, header[0..4], count + 9, .big);
    header[4] = 7;
    std.mem.writeInt(u32, header[5..9], 0, .big);
    std.mem.writeInt(u32, header[9..13], offset, .big);
    try stream.write_all(&header);
    try stream.write_all(payload[offset..][0..count]);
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
        if (!choked and pending == 0) pending = try request_next(stream, payload, offset);
    }
    return error.FrameBudgetExceeded;
}

fn request_next(stream: tcp.Channel, payload: []const u8, offset: usize) !usize {
    const pending = @min(block_bytes_max, payload.len - offset);
    var request: [17]u8 = .{ 0, 0, 0, 13, 6, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 };
    std.mem.writeInt(u32, request[9..13], @intCast(offset), .big);
    std.mem.writeInt(u32, request[13..17], @intCast(pending), .big);
    try stream.write_all(&request);
    return pending;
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

fn report(io: Io, payload: []const u8, initiator: bool, seeding: bool) !void {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(payload, &digest, .{});
    var buffer: [512]u8 = undefined;
    var output = Io.File.stdout().writer(io, &buffer);
    try output.interface.print(
        "{{\"verdict\":\"passed\",\"tls\":true,\"initiator\":{}," ++
            "\"seeding\":{},\"bytes\":{d},\"sha256\":\"{x}\"}}\n",
        .{ initiator, seeding, payload.len, &digest },
    );
    try output.interface.flush();
}
