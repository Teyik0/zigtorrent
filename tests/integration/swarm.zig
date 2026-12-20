const std = @import("std");
const testing_io = @import("io_testing").io();
const Io = std.Io;
const context = @import("context.zig");
const fixture = @import("fixture.zig");
const network = @import("network.zig");
const tracker = @import("udp_tracker.zig");
const tcp_peer = @import("tcp_peer.zig");

const Mode = enum {
    complementary,
    fragmented,
    silent,
    full,
    corrupt,
    replacement,
    partial,
    after_partial,
    stalled,
    after_stall,
    oversized,
    disconnect,
    after_failure,
};
const PeerOptions = struct {
    index: u1,
    mode: Mode,
    available: u8,
    timeout_ms: u32,
};
const TransferOptions = struct {
    modes: [2]Mode,
    available: [2]u8,
    timeout: []const u8 = "5000",
    fixture_timeout_ms: u32 = 5000,
};
const Gate = struct {
    requested: std.atomic.Value(u8) = .init(0),
    both_requested: Io.Event = .unset,
    silent_ready: Io.Event = .unset,
    silent_closed: std.atomic.Value(bool) = .init(false),
    corrupt_requested: Io.Event = .unset,
    replacement_ready: Io.Event = .unset,
    partial_requested: Io.Event = .unset,
    stalled_requested: Io.Event = .unset,
    stalled_closed: std.atomic.Value(bool) = .init(false),
    failed_closed: Io.Event = .unset,
};
const Record = struct {
    pieces: u8 = 0,
    blocks: usize = 0,
    piece_blocks: [2]usize = @splat(0),
    stalled_ms: i64 = 0,
    cancels: u8 = 0,
    client_closed: bool = false,
    fragmented_blocks: usize = 0,
};
const Peer = struct {
    io: Io,
    listener: *Io.net.Server,
    data: *const fixture.Fixture,
    identity: *tcp_peer.Observations,
    options: PeerOptions,
    gate: *Gate,
    record: *Record,
};

fn run_peer(peer: Peer) anyerror!void {
    try network.bounded(peer.io, exchange, .{peer}, peer.options.timeout_ms);
}

fn exchange(peer: Peer) !void {
    const stream = try peer.listener.accept(peer.io);
    defer {
        stream.close(peer.io);
        if (peer.options.mode == .disconnect) peer.gate.failed_closed.set(peer.io);
    }
    if (peer.options.mode == .fragmented) try set_tcp_no_delay(stream);
    const connection: network.Connection = .{
        .io = peer.io,
        .stream = stream,
        .timeout = network.deadline(peer.io, peer.options.timeout_ms),
    };
    var hello: [68]u8 = undefined;
    try connection.read_exact(&hello);
    try std.testing.expectEqualStrings("\x13BitTorrent protocol", hello[0..20]);
    try std.testing.expectEqualSlices(u8, &peer.data.info_hash, hello[28..48]);
    try peer.identity.ready.waitTimeout(peer.io, connection.timeout);
    const identity = peer.identity.identity orelse return error.MissingIdentity;
    try std.testing.expectEqualSlices(u8, &identity, hello[48..68]);
    if (peer.options.mode == .silent) {
        peer.gate.silent_ready.set(peer.io);
        _ = try expect_stalled_closed(connection);
        peer.gate.silent_closed.store(true, .release);
        return;
    }
    @memset(hello[20..28], 0);
    @memset(hello[48..68], @as(u8, 'A') + @as(u8, peer.options.index));
    try connection.write_all(&hello);
    if (peer.options.mode == .disconnect) return;
    if (peer.options.mode == .oversized) {
        try oversized_prefix(peer, connection);
        return;
    }
    if (peer.options.mode == .after_failure) {
        try peer.gate.failed_closed.waitTimeout(peer.io, connection.timeout);
    }
    if (peer.options.mode == .after_partial) {
        try peer.gate.partial_requested.waitTimeout(peer.io, connection.timeout);
    }
    if (peer.options.mode == .after_stall) {
        try peer.gate.stalled_requested.waitTimeout(peer.io, connection.timeout);
    }
    const announcements = [_]u8{ 0, 0, 0, 2, 5, peer.options.available, 0, 0, 0, 1, 1 };
    try connection.write_all(&announcements);
    try requests(peer, connection);
}

fn oversized_prefix(peer: Peer, connection: network.Connection) !void {
    var prefix: [4]u8 = undefined;
    std.mem.writeInt(u32, &prefix, 20000, .big);
    try connection.write_all(&prefix);
    var buffer: [32]u8 = undefined;
    for (0..8) |_| {
        const message = connection.read_frame(&buffer) catch |err| switch (err) {
            error.EndOfStream, error.ConnectionResetByPeer, error.SocketUnconnected => {
                peer.record.client_closed = true;
                peer.gate.failed_closed.set(peer.io);
                return;
            },
            else => return err,
        };
        if (message.len != 0 and message[0] == 6) return error.UnexpectedRequest;
    }
    return error.FrameBudgetExhausted;
}

fn expect_stalled_closed(connection: network.Connection) !u8 {
    var bytes: [16]u8 = undefined;
    var have_mask: u8 = 0;
    var cancel_mask: u8 = 0;
    for (0..5) |_| {
        const message = connection.read_frame(&bytes) catch |err| switch (err) {
            error.EndOfStream, error.ConnectionResetByPeer, error.SocketUnconnected => {
                return @popCount(cancel_mask);
            },
            else => return err,
        };
        if (message.len == 5 and message[0] == 4) {
            const index = std.mem.readInt(u32, message[1..5], .big);
            if (index > 1) return error.InvalidHave;
            const bit = @as(u8, 1) << @as(u3, @intCast(index));
            if (have_mask & bit != 0) return error.DuplicateHave;
            have_mask |= bit;
            continue;
        }
        if (message.len != 13 or message[0] != 8) return error.InvalidCancel;
        if (std.mem.readInt(u32, message[1..5], .big) != 0 or
            std.mem.readInt(u32, message[9..13], .big) != 16384) return error.InvalidCancel;
        const begin = std.mem.readInt(u32, message[5..9], .big);
        if (begin != 0 and begin != 16384) return error.InvalidCancel;
        const bit = @as(u8, 1) << @as(u3, @intCast(begin / 16384));
        if (cancel_mask & bit != 0) return error.DuplicateCancel;
        cancel_mask |= bit;
    }
    return error.FrameBudgetExhausted;
}

fn requests(peer: Peer, connection: network.Connection) !void {
    var bytes: [16397]u8 = undefined;
    var replacement_sent = false;
    for (0..64) |_| {
        const message = connection.read_frame(&bytes) catch |err| switch (err) {
            error.EndOfStream, error.ConnectionResetByPeer, error.SocketUnconnected => return,
            else => return err,
        };
        if (message.len == 0 or message[0] != 6) continue;
        if (message.len != 13) return error.InvalidRequest;
        const block = Block{
            .index = std.mem.readInt(u32, message[1..5], .big),
            .begin = std.mem.readInt(u32, message[5..9], .big),
            .length = std.mem.readInt(u32, message[9..13], .big),
        };
        try validate_request(peer, block, replacement_sent);
        peer.record.pieces |= @as(u8, 1) << @intCast(block.index);
        peer.record.blocks += 1;
        peer.record.piece_blocks[block.index] += 1;
        if (peer.options.mode == .stalled) {
            const started_ms = Io.Clock.awake.now(peer.io).toMilliseconds();
            peer.gate.stalled_requested.set(peer.io);
            try drain_stalled_window(peer, connection, block);
            peer.record.stalled_ms = Io.Clock.awake.now(peer.io).toMilliseconds() - started_ms;
            peer.gate.stalled_closed.store(true, .release);
            return;
        }
        if (peer.options.mode == .corrupt) peer.gate.corrupt_requested.set(peer.io);
        try before_response(peer, connection, block.begin);
        try send_block(peer, connection, block);
        if (peer.options.mode == .partial and block.index == 1) {
            peer.gate.partial_requested.set(peer.io);
            return;
        }
        if (peer.options.mode == .replacement and block.index == 1 and !replacement_sent) {
            try peer.gate.corrupt_requested.waitTimeout(peer.io, connection.timeout);
            try connection.write_all("\x00\x00\x00\x05\x04\x00\x00\x00\x00");
            replacement_sent = true;
            peer.gate.replacement_ready.set(peer.io);
        }
    }
    return error.FrameBudgetExhausted;
}

fn drain_stalled_window(peer: Peer, connection: network.Connection, first: Block) !void {
    if (first.index != 0 or first.begin != 0 or first.length != 16384) {
        return error.InvalidRequest;
    }
    var bytes: [17]u8 = undefined;
    const message = try connection.read_frame(&bytes);
    if (message.len != 13 or message[0] != 6) return error.InvalidRequest;
    const second = Block{
        .index = std.mem.readInt(u32, message[1..5], .big),
        .begin = std.mem.readInt(u32, message[5..9], .big),
        .length = std.mem.readInt(u32, message[9..13], .big),
    };
    try validate_request(peer, second, false);
    if (second.index != 0 or second.begin != 16384 or second.length != 16384) {
        return error.InvalidRequest;
    }
    peer.record.blocks += 1;
    peer.record.cancels = try expect_stalled_closed(connection);
}

fn validate_request(peer: Peer, block: Block, replacement_sent: bool) !void {
    if (block.index > 1 or block.length == 0 or block.length > 16384) {
        return error.InvalidRequest;
    }
    const advertised = peer.options.available | @as(u8, if (replacement_sent) 0x80 else 0);
    if (advertised & (@as(u8, 0x80) >> @intCast(block.index)) == 0) {
        return error.UnavailablePieceRequested;
    }
    const start = @as(u64, block.index) * fixture.piece_len;
    const length = @min(start + fixture.piece_len, peer.data.data.len) - start;
    if (block.begin > length or block.length > length - block.begin) return error.InvalidRequest;
}

fn before_response(peer: Peer, connection: network.Connection, begin: u32) !void {
    switch (peer.options.mode) {
        .complementary, .fragmented => {
            const mask = @as(u8, 1) << peer.options.index;
            const previous = peer.gate.requested.fetchOr(mask, .acq_rel);
            if (previous | mask == 3) peer.gate.both_requested.set(peer.io);
            try peer.gate.both_requested.waitTimeout(peer.io, connection.timeout);
        },
        .full => try peer.gate.silent_ready.waitTimeout(peer.io, connection.timeout),
        .corrupt => if (begin != 0) {
            try peer.gate.replacement_ready.waitTimeout(peer.io, connection.timeout);
        },
        .silent,
        .replacement,
        .partial,
        .after_partial,
        .stalled,
        .after_stall,
        .oversized,
        .disconnect,
        .after_failure,
        => {},
    }
}

const Block = struct { index: u32, begin: u32, length: u32 };

fn send_block(peer: Peer, connection: network.Connection, block: Block) !void {
    var bytes: [16397]u8 = undefined;
    std.mem.writeInt(u32, bytes[0..4], block.length + 9, .big);
    bytes[4] = 7;
    std.mem.writeInt(u32, bytes[5..9], block.index, .big);
    std.mem.writeInt(u32, bytes[9..13], block.begin, .big);
    const start = @as(usize, block.index) * fixture.piece_len + block.begin;
    @memcpy(bytes[13..][0..block.length], peer.data.data[start..][0..block.length]);
    if (peer.options.mode == .corrupt) bytes[13] ^= 1;
    if (peer.options.mode == .fragmented) {
        try send_fragmented(connection, bytes[0 .. 13 + block.length]);
        peer.record.fragmented_blocks += 1;
        return;
    }
    if (peer.options.mode == .partial and block.index == 1) {
        try connection.write_all(bytes[0..12]);
    } else try connection.write_all(bytes[0 .. 13 + block.length]);
}

fn set_tcp_no_delay(stream: Io.net.Stream) !void {
    if (@import("builtin").os.tag == .windows) {
        return error.SkipZigTest;
    } else {
        const enabled: c_int = 1;
        try std.posix.setsockopt(
            stream.socket.handle,
            std.posix.IPPROTO.TCP,
            std.posix.TCP.NODELAY,
            std.mem.asBytes(&enabled),
        );
    }
}

fn send_fragmented(connection: network.Connection, bytes: []const u8) !void {
    if (bytes.len <= 13) return error.InvalidBlock;
    const middle = 13 + (bytes.len - 13) / 2;
    try connection.write_all(bytes[0..2]);
    try connection.io.sleep(.fromMilliseconds(60), .awake);
    try connection.write_all(bytes[2..middle]);
    try connection.io.sleep(.fromMilliseconds(60), .awake);
    try connection.write_all(bytes[middle..]);
}

fn transfer(options: TransferOptions) !struct { records: [2]Record, elapsed_ms: i64 } {
    const io = testing_io;
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    var gate: Gate = .{};
    var records: [2]Record = .{ .{}, .{} };
    var identities: [2]tcp_peer.Observations = .{ .{}, .{} };
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var listeners: [2]Io.net.Server = undefined;
    var listeners_len: usize = 0;
    defer for (listeners[0..listeners_len]) |*listener| listener.deinit(io);
    var workers: [2]Io.Future(anyerror!void) = undefined;
    var workers_len: usize = 0;
    defer for (workers[0..workers_len]) |*worker| {
        _ = worker.cancel(io) catch {};
    };
    var ports: [2]u16 = undefined;
    for (0..2) |index| {
        listeners[index] = try address.listen(io, .{ .kernel_backlog = 1 });
        listeners_len += 1;
        ports[index] = listeners[index].socket.address.getPort();
        workers[index] = try io.concurrent(run_peer, .{Peer{
            .io = io,
            .listener = &listeners[index],
            .data = &test_context.data,
            .identity = &identities[index],
            .options = .{
                .index = @intCast(index),
                .mode = options.modes[index],
                .available = options.available[index],
                .timeout_ms = options.fixture_timeout_ms,
            },
            .gate = &gate,
            .record = &records[index],
        }});
        workers_len += 1;
    }
    var socket = try address.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer socket.close(io);
    var tracker_worker = try io.concurrent(tracker.serve, .{
        io, &socket, &ports, &identities, &test_context.data,
    });
    defer _ = tracker_worker.cancel(io) catch {};
    var endpoint: [64]u8 = undefined;
    const text = try std.fmt.bufPrint(&endpoint, "{f}", .{socket.address});
    const started_ms = Io.Clock.awake.now(io).toMilliseconds();
    try context.expect_result(try test_context.invoke(&.{
        "get", "data.torrent", text, "download", options.timeout,
    }), null);
    const elapsed_ms = Io.Clock.awake.now(io).toMilliseconds() - started_ms;
    try tracker_worker.await(io);
    for (&workers) |*worker| try worker.await(io);
    try test_context.expect_file("download", &test_context.data.data);
    if (options.modes[0] == .silent) try std.testing.expect(gate.silent_closed.load(.acquire));
    if (options.modes[0] == .stalled) try std.testing.expect(gate.stalled_closed.load(.acquire));
    return .{ .records = records, .elapsed_ms = elapsed_ms };
}

test "integration swarm: complementary peers overlap requests and assemble verified output" {
    const result = try transfer(.{
        .modes = .{ .complementary, .complementary },
        .available = .{ 0x80, 0x40 },
    });
    try std.testing.expectEqual(@as(u8, 1), result.records[0].pieces);
    try std.testing.expectEqual(@as(u8, 2), result.records[1].pieces);
    try std.testing.expectEqual(@as(usize, 2), result.records[0].blocks);
    try std.testing.expectEqual(@as(usize, 1), result.records[1].blocks);
}

test "integration swarm: healthy peer completes and closes a simultaneous silent handshake" {
    const result = try transfer(.{
        .modes = .{ .silent, .full },
        .available = .{ 0, 0xc0 },
    });
    try std.testing.expectEqual(@as(u8, 0), result.records[0].pieces);
    try std.testing.expectEqual(@as(u8, 3), result.records[1].pieces);
    try std.testing.expect(result.elapsed_ms < 2500);
}

test "integration swarm: corrupt lease is reclaimed by an already connected peer" {
    const result = try transfer(.{
        .modes = .{ .corrupt, .replacement },
        .available = .{ 0x80, 0x40 },
    });
    try std.testing.expectEqual(@as(u8, 1), result.records[0].pieces);
    try std.testing.expectEqual(@as(u8, 3), result.records[1].pieces);
    const corrupt_piece_blocks = fixture.piece_len / 16384;
    const replacement = result.records[1];
    try std.testing.expectEqual(@as(usize, 1), replacement.piece_blocks[1]);
    try std.testing.expect(replacement.piece_blocks[0] >= corrupt_piece_blocks);
    try std.testing.expect(replacement.piece_blocks[0] <= 2 * corrupt_piece_blocks);
}

test "integration swarm: completed piece survives a truncated parallel peer without redownload" {
    const result = try transfer(.{
        .modes = .{ .partial, .after_partial },
        .available = .{ 0xc0, 0xc0 },
    });
    try std.testing.expectEqual(@as(u8, 3), result.records[0].pieces);
    try std.testing.expect(result.records[1].pieces & 2 != 0);
    try std.testing.expect(result.records[1].blocks <= 3);
}

test "integration swarm: healthy endgame cancels a stalled lease while connected" {
    const result = try transfer(.{
        .modes = .{ .stalled, .after_stall },
        .available = .{ 0x80, 0xc0 },
        .timeout = "8000",
        .fixture_timeout_ms = 7000,
    });
    try std.testing.expectEqual(@as(u8, 1), result.records[0].pieces);
    try std.testing.expectEqual(@as(usize, 2), result.records[0].blocks);
    try std.testing.expectEqual(@as(u8, 2), result.records[0].cancels);
    try std.testing.expectEqual(@as(u8, 3), result.records[1].pieces);
    try std.testing.expectEqual(@as(usize, 3), result.records[1].blocks);
    try std.testing.expect(result.elapsed_ms < 6500);
}

test "integration swarm: oversized frame prefix is isolated while another peer completes" {
    const result = try transfer(.{
        .modes = .{ .oversized, .after_failure },
        .available = .{ 0, 0xc0 },
    });
    try std.testing.expect(result.records[0].client_closed);
    try std.testing.expectEqual(@as(usize, 0), result.records[0].blocks);
    try std.testing.expectEqual(@as(u8, 3), result.records[1].pieces);
    try std.testing.expectEqual(@as(usize, 3), result.records[1].blocks);
}

test "integration swarm: disconnect after handshake leaves the healthy peer running" {
    const result = try transfer(.{
        .modes = .{ .disconnect, .after_failure },
        .available = .{ 0, 0xc0 },
    });
    try std.testing.expectEqual(@as(usize, 0), result.records[0].blocks);
    try std.testing.expectEqual(@as(u8, 3), result.records[1].pieces);
    try std.testing.expectEqual(@as(usize, 3), result.records[1].blocks);
}

test "integration swarm: fragmented prefix and body survive multiple receive poll timeouts" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    const result = try transfer(.{
        .modes = .{ .fragmented, .complementary },
        .available = .{ 0x80, 0x40 },
    });
    try std.testing.expectEqual(@as(u8, 1), result.records[0].pieces);
    try std.testing.expectEqual(@as(usize, 2), result.records[0].blocks);
    try std.testing.expectEqual(@as(usize, 2), result.records[0].fragmented_blocks);
    try std.testing.expectEqual(@as(u8, 2), result.records[1].pieces);
    try std.testing.expectEqual(@as(usize, 1), result.records[1].blocks);
}
