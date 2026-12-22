const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const utp_address = @import("../net/utp/address.zig");
const Io = std.Io;
const tcp = @import("../net/tcp.zig");
const seed = @import("seed.zig");
const peer_failure = @import("../net/peer_failure.zig");
const transport_attempt = @import("../net/transport_attempt.zig");
const connect = @import("../net/tcp_deadline.zig");
const tcp_peer = @import("../net/tcp_peer.zig");
const mse = @import("../net/mse/root.zig");
const proxy = @import("../net/proxy/root.zig");
const ip_filter_module = @import("../net/ip_filter_controller.zig");
const utp = @import("../net/utp/stream.zig");
const wire = @import("../peer/hash.zig");
const metainfo = @import("../torrent/metainfo_v2.zig");
const bundle = @import("../torrent/v2_bundle.zig");
const merkle = @import("../torrent/merkle.zig");

pub const frames_max = 8192;
pub const Buffers = struct { hashes: []u8, incoming: []u8, outgoing: []u8 };
pub const Options = struct {
    peer_filter: ?*ip_filter_module.Controller = null,
    encryption: mse.policy.Settings = .{},
    proxy: ?proxy.Config = null,
    transport: tcp.Transport = .tcp,
    transport_fallback: bool = false,
    utp_workspace: ?*utp.Workspace = null,
    address: Io.net.IpAddress,
    timeout_ms: u32 = 30000,
    deadline: ?Io.Clock.Timestamp = null,
    peer_id: ?[20]u8 = null,
};

pub fn fetch(
    io: Io,
    torrent: metainfo.Torrent,
    plan: bundle.Plan,
    buffers: Buffers,
    options: Options,
) !void {
    try validate_transport(torrent, plan, buffers, options);
    try validate_plan(torrent, plan, buffers.hashes);
    if (options.timeout_ms == 0 or options.timeout_ms > 60000) return error.InvalidTimeout;
    if (plan.layers.len == 0) return;
    try validate_frames(buffers.incoming, buffers.outgoing);
    try validate_buffers(torrent, plan, buffers.hashes, buffers.incoming, buffers.outgoing);
    if (options.address.getPort() == 0) return error.InvalidPort;
    const timeout = if (options.deadline) |deadline|
        Io.Timeout{ .deadline = deadline }
    else
        (Io.Timeout{ .duration = .{
            .clock = .awake,
            .raw = .fromMilliseconds(options.timeout_ms),
        } }).toDeadline(io);
    if (!options.transport_fallback) return fetch_attempt(io, torrent, plan, buffers, options, .{
        .operation = timeout,
        .finish = timeout,
    });
    var attempt = options;
    attempt.transport_fallback = false;
    attempt.timeout_ms = @min(options.timeout_ms, 3000);
    if (attempt.peer_id == null) {
        attempt.peer_id = try seed.local_peer_id(io);
    }
    return fetch_attempt(io, torrent, plan, buffers, attempt, .{
        .operation = try transport_attempt.timeout(io, timeout, .initial),
        .finish = timeout,
    }) catch |err| {
        if (err != error.HashRequestRejected and !peer_failure.transport_retryable(err)) return err;
        attempt.transport = if (options.transport == .tcp) .utp else .tcp;
        return fetch_attempt(io, torrent, plan, buffers, attempt, .{
            .operation = try transport_attempt.timeout(io, timeout, .alternate),
            .finish = timeout,
        });
    };
}

fn fetch_attempt(
    io: Io,
    torrent: metainfo.Torrent,
    plan: bundle.Plan,
    buffers: Buffers,
    options: Options,
    deadlines: transport_attempt.Deadlines,
) !void {
    var encryption: mse.duplex.Duplex = undefined;
    var connection = try Connection.open(io, options, deadlines, .{
        .settings = options.encryption,
        .info_hash = torrent.info_hash[0..20].*,
        .state = &encryption,
    });
    defer connection.close(io);
    const channel = connection.channel(io, deadlines.operation, buffers.incoming);
    defer finish_best_effort(io, channel, deadlines.finish);
    const peer_id = options.peer_id orelse try seed.local_peer_id(io);
    try channel.exchange_handshake(.{
        .info_hash = torrent.info_hash[0..20].*,
        .peer_id = peer_id,
    });
    try exchange_with_output(channel, torrent, plan, buffers.hashes, buffers.outgoing);
}

const Connection = union(tcp.Transport) {
    tcp: tcp_peer.Connection,
    utp: tcp_peer.UtpLink,

    fn open(
        io: Io,
        options: Options,
        deadlines: transport_attempt.Deadlines,
        encryption: tcp_peer.Encryption,
    ) !Connection {
        const settings = tcp_peer.encryption_for(
            encryption.settings,
            encryption.info_hash,
            encryption.state,
            null,
        );
        return switch (options.transport) {
            .tcp => .{ .tcp = try tcp_peer.Connection.open(io, .{
                .address = options.address,
                .timeout = deadlines.operation,
                .peer_filter = options.peer_filter,
                .encryption = settings,
                .proxy = options.proxy,
            }) },
            .utp => .{ .utp = try open_utp(io, options, deadlines, settings) },
        };
    }

    fn open_utp(
        io: Io,
        options: Options,
        deadlines: transport_attempt.Deadlines,
        settings: ?tcp_peer.Encryption,
    ) !tcp_peer.UtpLink {
        if (options.peer_filter) |filter| try filter.require_peer(io, options.address);
        try tcp_peer.require_utp_route(options.proxy);
        try utp_address.validate_peer(options.address);
        const workspace = options.utp_workspace orelse return error.InvalidBuffers;
        const hard_finish_us = std.math.maxInt(u64);
        return tcp_peer.connect_secure_utp(io, .{
            .stream = .{
                .address = options.address,
                .timeout_ms = options.timeout_ms,
                .finish_us = try utp.timeout_finish_us(io, deadlines.operation, hard_finish_us),
                .connection_finish_us = try utp.timeout_finish_us(
                    io,
                    deadlines.finish,
                    hard_finish_us,
                ),
            },
            .workspace = workspace,
            .encryption = settings,
            .timeout = deadlines.operation,
        });
    }

    fn channel(self: *Connection, io: Io, timeout: Io.Timeout, frame: []u8) tcp.Channel {
        var result: tcp.Channel = .{
            .frame = frame,
            .layout = .{ .piece_count = 0, .piece_length_bytes = 1, .last_piece_length_bytes = 0 },
        };
        switch (self.*) {
            .tcp => |connection| {
                result.network = .{ .io = io, .stream = connection.stream, .timeout = timeout };
                result.ip_filter_lease = connection.filter_lease;
                result.encryption = connection.channel_encryption();
            },
            .utp => |*link| {
                result.utp = &link.stream;
                result.encryption = link.encryption;
            },
        }
        result.set_timeout(timeout);
        return result;
    }

    fn close(self: *Connection, io: Io) void {
        switch (self.*) {
            .tcp => |*connection| connection.close(io),
            .utp => |*link| link.deinit(),
        }
    }
};

fn finish_best_effort(io: Io, channel: tcp.Channel, timeout: Io.Timeout) void {
    const protection = io.swapCancelProtection(.blocked);
    defer _ = io.swapCancelProtection(protection);
    var closing = channel;
    closing.set_timeout(timeout);
    closing.finish_or_abort(tcp.bounded_timeout(io, timeout, 25)) catch {};
}

fn validate_transport(
    torrent: metainfo.Torrent,
    plan: bundle.Plan,
    buffers: Buffers,
    options: Options,
) !void {
    if (options.transport != .utp and !options.transport_fallback) return;
    try utp_address.validate_peer(options.address);
    const transport = options.utp_workspace orelse return error.InvalidBuffers;
    const sources = [_][]const u8{
        torrent.source,
        std.mem.sliceAsBytes(torrent.files),
        std.mem.sliceAsBytes(torrent.path_components),
        std.mem.sliceAsBytes(plan.layers),
        buffers.hashes,
        buffers.incoming,
        buffers.outgoing,
    };
    for (sources) |source| {
        if (overlap(std.mem.asBytes(transport), source)) return error.BufferOverlap;
    }
}

pub fn exchange(
    channel: tcp.Channel,
    torrent: metainfo.Torrent,
    plan: bundle.Plan,
    hashes: []u8,
) !void {
    var outgoing: [wire.header_bytes]u8 = undefined;
    try exchange_with_output(channel, torrent, plan, hashes, &outgoing);
}

fn exchange_with_output(
    channel: tcp.Channel,
    torrent: metainfo.Torrent,
    plan: bundle.Plan,
    hashes: []u8,
    outgoing: []u8,
) !void {
    try validate_plan(torrent, plan, hashes);
    if (plan.layers.len == 0) return;
    try validate_frames(channel.frame, outgoing);
    try validate_buffers(torrent, plan, hashes, channel.frame, outgoing);
    var frames: u32 = 0;
    for (plan.layers) |layer| {
        var index: u32 = 0;
        while (index < layer.piece_count) {
            const request = try request_for(torrent, layer, index);
            try write_raw(channel, try wire.encode(.{ .request = request }, outgoing));
            const response = try receive(channel, request, outgoing, &frames);
            try wire.verify(response, .{
                .length_bytes = layer.file_length_bytes,
                .pieces_root = layer.root,
            });
            const count = @min(request.length, layer.piece_count - index);
            const offset = @as(usize, layer.offset_bytes) + @as(usize, index) * 32;
            @memcpy(hashes[offset..][0 .. count * 32], response.hashes[0 .. count * 32]);
            index += count;
        }
    }
}

fn request_for(torrent: metainfo.Torrent, layer: bundle.Layer, index: u32) !wire.Request {
    const height: u32 = if (layer.piece_count <= 1) 0 else 32 - @clz(layer.piece_count - 1);
    const length: u32 = if (height > 9) 512 else @as(u32, 1) << @intCast(height);
    const request: wire.Request = .{
        .root = layer.root,
        .base_layer = try merkle.piece_height(torrent.piece_length_bytes),
        .index = index,
        .length = length,
        .proof_layers = height - 1,
    };
    try wire.validate_file(request, .{
        .length_bytes = layer.file_length_bytes,
        .pieces_root = layer.root,
    });
    return request;
}

fn receive(
    channel: tcp.Channel,
    pending: wire.Request,
    outgoing: []u8,
    frames: *u32,
) !wire.Hashes {
    while (frames.* < frames_max) {
        frames.* += 1;
        const frame = try channel.receive_frame();
        if (frame.len == 4) continue;
        switch (frame[4]) {
            21 => {
                const request = (try wire.decode(frame)).request;
                try write_raw(channel, try wire.encode(.{ .reject = request }, outgoing));
            },
            22 => {
                const response = (try wire.decode(frame)).hashes;
                if (!std.meta.eql(pending, response.request)) return error.MismatchedHashResponse;
                return response;
            },
            23 => {
                const request = (try wire.decode(frame)).reject;
                if (!std.meta.eql(pending, request)) return error.MismatchedHashResponse;
                return error.HashRequestRejected;
            },
            else => try validate_control(frame),
        }
    }
    return error.HashFrameLimit;
}

fn validate_control(frame: []const u8) !void {
    const length = frame.len - 4;
    switch (frame[4]) {
        0...3 => if (length != 1) return error.InvalidMessageLength,
        4 => if (length != 5) return error.InvalidMessageLength,
        5 => if (length > 1 + metainfo.pieces_max / 8) return error.MessageTooLarge,
        20 => if (length < 2 or length > 32770) return error.InvalidMessageLength,
        else => return error.UnexpectedPeerMessage,
    }
}

fn validate_frames(incoming: []u8, outgoing: []u8) !void {
    if (incoming.len < wire.frame_bytes_max or outgoing.len < wire.header_bytes)
        return error.BufferTooSmall;
}

fn validate_plan(torrent: metainfo.Torrent, plan: bundle.Plan, hashes: []u8) !void {
    if (torrent.source.len > metainfo.source_bytes_scaled_max or
        torrent.files.len > metainfo.files_scaled_max or
        plan.layers.len > metainfo.files_max or
        plan.hashes_bytes_len > metainfo.source_bytes_max or
        plan.metainfo_bytes_len > metainfo.source_bytes_max) return error.InputTooLarge;
    if (torrent.files.len == 0) return error.InvalidLayerPlan;
    if (hashes.len < plan.hashes_bytes_len) return error.BufferTooSmall;
    if (torrent.piece_length_bytes > 64 * 1024 * 1024) return error.PieceTooLarge;
    _ = try merkle.piece_height(torrent.piece_length_bytes);
    var count: usize = 0;
    for (plan.layers, 0..) |layer, index| {
        if (index != 0 and std.mem.order(u8, &plan.layers[index - 1].root, &layer.root) != .lt)
            return error.InvalidLayerPlan;
        const pieces = expected_count(layer.file_length_bytes, torrent.piece_length_bytes);
        if (layer.piece_count < 2 or layer.piece_count > metainfo.pieces_max or
            layer.file_length_bytes <= torrent.piece_length_bytes or
            layer.piece_count != pieces or
            layer.offset_bytes != count or layer.length_bytes != @as(u64, layer.piece_count) * 32)
            return error.InvalidLayerPlan;
        if (count > plan.hashes_bytes_len or layer.length_bytes > plan.hashes_bytes_len - count)
            return error.InvalidLayerPlan;
        count += layer.length_bytes;
        if (!try has_file(torrent, layer)) return error.InvalidLayerPlan;
    }
    if (count != plan.hashes_bytes_len) return error.InvalidLayerPlan;
    try validate_files(torrent, plan.layers);
}

fn validate_files(torrent: metainfo.Torrent, layers: []const bundle.Layer) !void {
    var pieces: u64 = 0;
    var length_bytes: u64 = 0;
    for (torrent.files) |file| {
        const count = expected_count(file.length_bytes, torrent.piece_length_bytes);
        if (file.piece_start != pieces or file.piece_count != count or
            pieces > metainfo.pieces_max or count > metainfo.pieces_max - pieces)
            return error.InvalidLayerPlan;
        pieces += count;
        length_bytes = std.math.add(u64, length_bytes, file.length_bytes) catch
            return error.InvalidLayerPlan;
        if (file.length_bytes <= torrent.piece_length_bytes) continue;
        const root = try file_root(torrent, file);
        var found = false;
        for (layers) |layer| if (std.mem.eql(u8, &root, &layer.root)) {
            if (layer.file_length_bytes != file.length_bytes) return error.InvalidLayerPlan;
            found = true;
            break;
        };
        if (!found) return error.InvalidLayerPlan;
    }
    if (pieces != torrent.piece_count or length_bytes != torrent.length_bytes or
        torrent.aligned_length_bytes != pieces * torrent.piece_length_bytes)
        return error.InvalidLayerPlan;
}

fn has_file(torrent: metainfo.Torrent, layer: bundle.Layer) !bool {
    for (torrent.files) |file| {
        if (file.length_bytes != layer.file_length_bytes) continue;
        if (std.mem.eql(u8, &(try file_root(torrent, file)), &layer.root)) return true;
    }
    return false;
}

fn file_root(torrent: metainfo.Torrent, file: metainfo.File) !merkle.Hash {
    const span = file.pieces_root orelse return error.InvalidLayerPlan;
    if (span.start > span.end or span.end > torrent.source.len or span.end - span.start != 32)
        return error.InvalidLayerPlan;
    return torrent.source[span.start..][0..32].*;
}

fn expected_count(length_bytes: u64, piece_bytes: u64) u64 {
    return length_bytes / piece_bytes + @intFromBool(length_bytes % piece_bytes != 0);
}

fn overlap(first: []const u8, second: []const u8) bool {
    if (first.len == 0 or second.len == 0) return false;
    const first_start = @intFromPtr(first.ptr);
    const second_start = @intFromPtr(second.ptr);
    return if (first_start <= second_start)
        second_start - first_start < first.len
    else
        first_start - second_start < second.len;
}

fn validate_buffers(
    torrent: metainfo.Torrent,
    plan: bundle.Plan,
    hashes: []u8,
    incoming: []u8,
    outgoing: []u8,
) !void {
    if (overlap(hashes, incoming) or overlap(hashes, outgoing) or overlap(incoming, outgoing))
        return error.InvalidBuffers;
    const immutable = [_][]const u8{
        torrent.source,                                std.mem.sliceAsBytes(torrent.files),
        std.mem.sliceAsBytes(torrent.path_components), std.mem.sliceAsBytes(plan.layers),
    };
    const mutable = [_][]const u8{ hashes, incoming, outgoing };
    for (immutable) |source| for (mutable) |destination| {
        if (overlap(source, destination)) return error.InvalidBuffers;
    };
}

fn write_raw(channel: tcp.Channel, bytes: []const u8) !void {
    try channel.write_all(bytes);
}

const Fixture = struct {
    source: [192]u8 = undefined,
    files: [1]metainfo.File = undefined,
    layers: [1]bundle.Layer = undefined,
    input: [wire.frame_bytes_max]u8 = undefined,
    output: [wire.frame_bytes_max]u8 = undefined,
    frame: [wire.frame_bytes_max]u8 = undefined,
    hashes: [192]u8 = @splat(0xa5),

    fn torrent(self: *Fixture) !metainfo.Torrent {
        _ = try std.fmt.hexToBytes(
            &self.source,
            "adab913ef21b15e4d822a094c3a5adb2b9fb304a75f5e920a0a98be8f1007ba8" ++
                "6e340b9cffb37a989ca544e6bb780a2c78901d3fb33738768511a30617afa01d" ++
                "4bf5122f344554c53bde2ebb8cd2b7e3d1600ad631c385a5d7cce23c7785459a" ++
                "dbc1b4c900ffe48d575b5da5c638040125f65db0fe3e24494b76ea986457d986" ++
                "084fed08b978af4d7d196a7446a86b58009e636b611db16211b65a9aadff29c5" ++
                "e52d9c508c502347344d8c07ad91cbd6068afc75ff6292f062a09ca381c89e71",
        );
        self.files = .{.{
            .length_bytes = 4 * 32768 + 1,
            .piece_start = 0,
            .piece_count = 5,
            .path_components_start = 0,
            .path_components_count = 1,
            .pieces_root = .{ .start = 0, .end = 32 },
        }};
        self.layers = .{.{
            .root = self.source[0..32].*,
            .file_length_bytes = 4 * 32768 + 1,
            .piece_count = 5,
            .offset_bytes = 0,
            .length_bytes = 160,
        }};
        return .{
            .source = &self.source,
            .info = .{},
            .name = .{},
            .announce = .{},
            .files = &self.files,
            .path_components = &.{},
            .info_hash = @splat(0x52),
            .piece_length_bytes = 32768,
            .piece_count = 5,
            .length_bytes = 4 * 32768 + 1,
            .aligned_length_bytes = 5 * 32768,
            .private_torrent = false,
        };
    }

    fn plan(self: *Fixture) bundle.Plan {
        return .{ .layers = &self.layers, .hashes_bytes_len = 160, .metainfo_bytes_len = 500 };
    }

    fn response(self: *Fixture, request: wire.Request) ![]const u8 {
        var hashes: [256]u8 = undefined;
        @memcpy(hashes[0..160], self.source[32..]);
        const padding = merkle.zero_hash(1);
        for (5..8) |index| @memcpy(hashes[index * 32 ..][0..32], &padding);
        return wire.encode(.{ .hashes = .{ .request = request, .hashes = &hashes } }, &self.input);
    }

    fn run(self: *Fixture, torrent_value: metainfo.Torrent, input: []const u8) ![]const u8 {
        var reader: Io.Reader = .fixed(input);
        var writer: Io.Writer = .fixed(&self.output);
        try exchange(.{
            .reader = &reader,
            .writer = &writer,
            .frame = &self.frame,
            .layout = .{ .piece_count = 0, .piece_length_bytes = 1, .last_piece_length_bytes = 0 },
        }, torrent_value, self.plan(), &self.hashes);
        return writer.buffered();
    }
};

test "v2 layers: verified padded response commits only real piece hashes while choked" {
    var fixture: Fixture = .{};
    const torrent = try fixture.torrent();
    const request = try request_for(torrent, fixture.layers[0], 0);
    try std.testing.expectEqual(@as(u32, 8), request.length);
    try std.testing.expectEqual(@as(u32, 2), request.proof_layers);
    var transcript: [1024]u8 = undefined;
    var writer: Io.Writer = .fixed(&transcript);
    try writer.writeAll("\x00\x00\x00\x01\x00");
    try writer.writeAll("\x00\x00\x00\x00");
    try writer.writeAll(try fixture.response(request));
    const sent = try fixture.run(torrent, writer.buffered());
    try std.testing.expectEqualDeep(request, (try wire.decode(sent)).request);
    try std.testing.expectEqualSlices(u8, fixture.source[32..], fixture.hashes[0..160]);
    const poison: [32]u8 = @splat(0xa5);
    try std.testing.expectEqualSlices(u8, &poison, fixture.hashes[160..]);
}

test "v2 layers: mismatched and corrupt response never publishes unverified hashes" {
    var fixture: Fixture = .{};
    const torrent = try fixture.torrent();
    const request = try request_for(torrent, fixture.layers[0], 0);
    var changed = request;
    changed.root[31] ^= 1;
    try std.testing.expectError(
        error.MismatchedHashResponse,
        fixture.run(torrent, try fixture.response(changed)),
    );
    const corrupt = try fixture.response(request);
    fixture.input[wire.header_bytes] ^= 1;
    try std.testing.expectError(error.MerkleRootMismatch, fixture.run(torrent, corrupt));
    _ = try fixture.response(request);
    fixture.input[wire.header_bytes + 160] ^= 1;
    try std.testing.expectError(error.InvalidMerklePadding, fixture.run(torrent, corrupt));
    const poison: [192]u8 = @splat(0xa5);
    try std.testing.expectEqualSlices(u8, &poison, &fixture.hashes);
}

test "v2 layers: explicit rejection truncation unsolicited data and control flood fail bounded" {
    var fixture: Fixture = .{};
    const torrent = try fixture.torrent();
    const request = try request_for(torrent, fixture.layers[0], 0);
    const rejected = try wire.encode(.{ .reject = request }, &fixture.input);
    try std.testing.expectError(error.HashRequestRejected, fixture.run(torrent, rejected));
    const response = try fixture.response(request);
    try std.testing.expectError(error.TruncatedFrame, fixture.run(torrent, response[0..12]));
    var unexpected: [5]u8 = .{ 0, 0, 0, 1, 7 };
    try std.testing.expectError(error.UnexpectedPeerMessage, fixture.run(torrent, &unexpected));
    const input: [frames_max * 4]u8 = @splat(0);
    try std.testing.expectError(error.HashFrameLimit, fixture.run(torrent, &input));
}

test "v2 layers: plan validation and request pagination reject exhaustion before I O" {
    var fixture: Fixture = .{};
    const torrent = try fixture.torrent();
    var malformed = fixture.plan();
    malformed.hashes_bytes_len += 1;
    try std.testing.expectError(
        error.InvalidLayerPlan,
        validate_plan(torrent, malformed, &fixture.hashes),
    );
    malformed = fixture.plan();
    try std.testing.expectError(error.BufferTooSmall, validate_plan(torrent, malformed, &.{}));
    fixture.layers[0].offset_bytes = 32;
    try std.testing.expectError(
        error.InvalidLayerPlan,
        validate_plan(torrent, malformed, &fixture.hashes),
    );
    var layer = fixture.layers[0];
    layer.piece_count = 513;
    layer.file_length_bytes = 512 * 32768 + 1;
    const first = try request_for(torrent, layer, 0);
    const second = try request_for(torrent, layer, 512);
    try std.testing.expectEqual(@as(u32, 512), first.length);
    try std.testing.expectEqual(@as(u32, 9), first.proof_layers);
    try std.testing.expectEqual(@as(u32, 512), second.index);
    try std.testing.expectEqual(@as(u32, 512), second.length);
}

fn pagination_root(siblings: *[2]merkle.Hash) merkle.Hash {
    var tree: [1024]merkle.Hash = undefined;
    for (&tree, 0..) |*hash, index| hash.* = @splat(if (index < 513) 0xab else 0);
    var count: usize = tree.len;
    while (count > 2) {
        for (0..count / 2) |index| {
            tree[index] = merkle.parent(tree[index * 2], tree[index * 2 + 1]);
        }
        count /= 2;
    }
    siblings.* = tree[0..2].*;
    return merkle.parent(siblings[0], siblings[1]);
}

test "v2 layers: two correlated pages authenticate 513 hashes and ignore padded remainder" {
    var siblings: [2]merkle.Hash = undefined;
    const root = pagination_root(&siblings);
    const files = [_]metainfo.File{.{
        .length_bytes = 512 * 16384 + 1,
        .piece_start = 0,
        .piece_count = 513,
        .path_components_start = 0,
        .path_components_count = 1,
        .pieces_root = .{ .start = 0, .end = 32 },
    }};
    const layers = [_]bundle.Layer{.{
        .root = root,
        .file_length_bytes = files[0].length_bytes,
        .piece_count = 513,
        .offset_bytes = 0,
        .length_bytes = 513 * 32,
    }};
    const torrent: metainfo.Torrent = .{
        .source = &root,
        .info = .{},
        .name = .{},
        .announce = .{},
        .files = &files,
        .path_components = &.{},
        .info_hash = @splat(0x52),
        .piece_length_bytes = 16384,
        .length_bytes = files[0].length_bytes,
        .piece_count = 513,
        .aligned_length_bytes = 513 * 16384,
        .private_torrent = false,
    };
    const plan: bundle.Plan = .{
        .layers = &layers,
        .hashes_bytes_len = 513 * 32,
        .metainfo_bytes_len = 20000,
    };
    var transcript: [2 * wire.frame_bytes_max]u8 = undefined;
    var length: usize = 0;
    var payload: [513 * 32]u8 = undefined;
    for (0..2) |page| {
        @memset(payload[0 .. 512 * 32], 0);
        @memset(payload[0 .. (if (page == 0) @as(usize, 512) else 1) * 32], 0xab);
        @memcpy(payload[512 * 32 ..], &siblings[1 - page]);
        const request = try request_for(torrent, layers[0], @intCast(page * 512));
        length += (try wire.encode(.{ .hashes = .{
            .request = request,
            .hashes = &payload,
        } }, transcript[length..])).len;
    }
    var frame: [wire.frame_bytes_max]u8 = undefined;
    var sent: [2 * wire.header_bytes]u8 = undefined;
    var reader: Io.Reader = .fixed(transcript[0..length]);
    var writer: Io.Writer = .fixed(&sent);
    var hashes: [514 * 32]u8 = @splat(0xa5);
    try exchange(.{
        .reader = &reader,
        .writer = &writer,
        .frame = &frame,
        .layout = .{ .piece_count = 0, .piece_length_bytes = 1, .last_piece_length_bytes = 0 },
    }, torrent, plan, &hashes);
    for (hashes[0 .. 513 * 32]) |byte| try std.testing.expectEqual(@as(u8, 0xab), byte);
    for (hashes[513 * 32 ..]) |byte| try std.testing.expectEqual(@as(u8, 0xa5), byte);
    try std.testing.expectEqual(@as(u32, 512), (try wire.decode(sent[53..])).request.index);
}

test "v2 layers: empty plan needs no frame buffers socket or transport" {
    var fixture: Fixture = .{};
    var torrent = try fixture.torrent();
    fixture.files[0].length_bytes = 0;
    fixture.files[0].piece_count = 0;
    fixture.files[0].pieces_root = null;
    torrent.length_bytes = 0;
    torrent.piece_count = 0;
    torrent.aligned_length_bytes = 0;
    const plan: bundle.Plan = .{
        .layers = &.{},
        .hashes_bytes_len = 0,
        .metainfo_bytes_len = 25,
    };
    try fetch(testing_io, torrent, plan, .{
        .hashes = &.{},
        .incoming = &.{},
        .outgoing = &.{},
    }, .{ .address = .{ .ip4 = .loopback(0) } });
}

test "v2 layers: incoming hash requests receive fixed rejection before expected proof" {
    var fixture: Fixture = .{};
    const torrent = try fixture.torrent();
    const expected = try request_for(torrent, fixture.layers[0], 0);
    var request = expected;
    request.length = 1024;
    var transcript: [1024]u8 = undefined;
    const prefix = try wire.encode(.{ .reject = request }, &transcript);
    transcript[4] = 21;
    const response = try fixture.response(expected);
    @memcpy(transcript[prefix.len..][0..response.len], response);
    const sent = try fixture.run(torrent, transcript[0 .. prefix.len + response.len]);
    try std.testing.expectEqual(@as(usize, 2 * wire.header_bytes), sent.len);
    try std.testing.expectEqualDeep(request, (try wire.decode(sent[wire.header_bytes..])).reject);
}

test "v2 layers: aliased hash output cannot overwrite authenticated metadata or frames" {
    var fixture: Fixture = .{};
    const torrent = try fixture.torrent();
    const request = try request_for(torrent, fixture.layers[0], 0);
    var reader: Io.Reader = .fixed(try fixture.response(request));
    var writer: Io.Writer = .fixed(&fixture.output);
    const channel: tcp.Channel = .{
        .reader = &reader,
        .writer = &writer,
        .frame = &fixture.frame,
        .layout = .{ .piece_count = 0, .piece_length_bytes = 1, .last_piece_length_bytes = 0 },
    };
    try std.testing.expectError(
        error.InvalidBuffers,
        exchange(channel, torrent, fixture.plan(), &fixture.source),
    );
    try std.testing.expectError(
        error.InvalidBuffers,
        exchange(channel, torrent, fixture.plan(), fixture.frame[0..192]),
    );
    try std.testing.expectEqual(@as(usize, 0), writer.buffered().len);
}

test "v2 layers: bounded mutated transcripts never commit an invalid proof" {
    try std.testing.fuzz({}, fuzz_exchange, .{});
    var random = std.Random.Xoshiro256.init(0x0052_0021_0022_0512);
    var input: [128]u8 = undefined;
    for (0..1000) |_| {
        random.random().bytes(&input);
        var smith: std.testing.Smith = .{ .in = &input };
        try fuzz_exchange({}, &smith);
    }
}

fn fuzz_exchange(_: void, smith: *std.testing.Smith) !void {
    var fixture: Fixture = .{};
    const torrent = try fixture.torrent();
    const request = try request_for(torrent, fixture.layers[0], 0);
    const response = try fixture.response(request);
    const index = smith.index(response.len);
    fixture.input[index] ^= smith.value(u8);
    _ = fixture.run(torrent, response) catch {
        const poison: [192]u8 = @splat(0xa5);
        try std.testing.expectEqualSlices(u8, &poison, &fixture.hashes);
        return;
    };
    try std.testing.expectEqualSlices(u8, fixture.source[32..], fixture.hashes[0..160]);
}

const UtpLayerPeer = struct {
    listener: *utp.Listener,
    workspace: *utp.Workspace,
    fixture: *Fixture,
    corrupt: bool,
    observed_peer_id: ?*[20]u8 = null,
    tcp_closed: ?*std.atomic.Value(bool) = null,

    fn serve(self: *UtpLayerPeer) !void {
        var stream = try self.listener.accept(self.workspace);
        defer stream.deinit();
        const torrent = try self.fixture.torrent();
        const channel: tcp.Channel = .{
            .utp = &stream,
            .frame = &self.fixture.frame,
            .layout = .{ .piece_count = 0, .piece_length_bytes = 1, .last_piece_length_bytes = 0 },
        };
        var reserved: [8]u8 = @splat(0);
        reserved[7] = 0x10;
        const remote = try channel.exchange_handshake_features(.{
            .reserved = reserved,
            .info_hash = torrent.info_hash[0..20].*,
            .peer_id = @splat(0x61),
        });
        if (self.tcp_closed) |closed| try std.testing.expect(closed.load(.acquire));
        if (self.observed_peer_id) |identity| identity.* = remote.peer_id;
        try std.testing.expectEqual(@as(u8, 0), remote.reserved[7]);
        const request = (try wire.decode(try channel.receive_frame())).request;
        const response = try self.fixture.response(request);
        if (self.corrupt) self.fixture.input[wire.header_bytes] ^= 1;
        try channel.write_all(response);
        channel.finish_or_abort(.{ .duration = .{
            .clock = .awake,
            .raw = .fromMilliseconds(25),
        } }) catch {};
    }
};

fn test_utp_layers(corrupt: bool, ipv6: bool) !void {
    return run_utp_layer_case(.{ .corrupt = corrupt, .ipv6 = ipv6 });
}

const UtpLayerTest = struct { corrupt: bool = false, ipv6: bool = false, fallback: bool = false };

fn run_utp_layer_case(options: UtpLayerTest) !void {
    const corrupt = options.corrupt;
    const ipv6 = options.ipv6;
    var runtime: @import("../io/runtime.zig").Runtime = undefined;
    try runtime.init();
    defer runtime.deinit();
    const io = runtime.io();
    const client = try std.testing.allocator.create(utp.Workspace);
    defer std.testing.allocator.destroy(client);
    const server = try std.testing.allocator.create(utp.Workspace);
    defer std.testing.allocator.destroy(server);
    var listener = try utp.Listener.init(io, .{
        .address = if (ipv6) .{ .ip6 = .loopback(0) } else .{ .ip4 = .loopback(0) },
        .timeout_ms = 2000,
    });
    defer listener.deinit();
    var source: Fixture = .{};
    var destination: Fixture = .{};
    const torrent = try destination.torrent();
    var peer: UtpLayerPeer = .{
        .listener = &listener,
        .workspace = server,
        .fixture = &source,
        .corrupt = corrupt,
    };
    var future = try io.concurrent(UtpLayerPeer.serve, .{&peer});
    defer _ = future.cancel(io) catch {};
    const result = fetch(io, torrent, destination.plan(), .{
        .hashes = &destination.hashes,
        .incoming = &destination.frame,
        .outgoing = destination.output[0..wire.header_bytes],
    }, .{
        .address = listener.address,
        .transport = if (options.fallback) .tcp else .utp,
        .transport_fallback = options.fallback,
        .utp_workspace = client,
        .timeout_ms = 1000,
    });
    try expect_layer_result(result, &source, &destination, if (corrupt)
        error.MerkleRootMismatch
    else
        null);
    try future.await(io);
}

test "v2 layers uTP: real UDP proof authenticates and corrupted proof remains unpublished" {
    try test_utp_layers(false, false);
    try test_utp_layers(true, false);
}

test "v2 layers uTP: missing workspace and overlaps fail before network" {
    try invalid_transport_buffers(false);
}

test "v2 layers transport fallback: missing workspace and overlaps fail before TCP" {
    try invalid_transport_buffers(true);
}

fn invalid_transport_buffers(fallback: bool) !void {
    var fixture: Fixture = .{};
    const torrent = try fixture.torrent();
    const transport = try std.testing.allocator.create(utp.Workspace);
    defer std.testing.allocator.destroy(transport);
    const bytes = std.mem.asBytes(transport);
    const buffers: Buffers = .{
        .hashes = &fixture.hashes,
        .incoming = &fixture.frame,
        .outgoing = &fixture.output,
    };
    var options: Options = .{
        .address = .{ .ip4 = .loopback(1) },
        .transport = if (fallback) .tcp else .utp,
        .transport_fallback = fallback,
    };
    try std.testing.expectError(
        error.InvalidBuffers,
        fetch(testing_io, torrent, fixture.plan(), buffers, options),
    );
    options.utp_workspace = transport;
    inline for (.{ "hashes", "incoming", "outgoing" }) |field| {
        var aliased = buffers;
        @field(aliased, field) = bytes;
        try std.testing.expectError(
            error.BufferOverlap,
            fetch(testing_io, torrent, fixture.plan(), aliased, options),
        );
    }
    var aliased = torrent;
    aliased.source = bytes;
    try std.testing.expectError(
        error.BufferOverlap,
        fetch(testing_io, aliased, fixture.plan(), buffers, options),
    );
    aliased = torrent;
    aliased.files = @as([*]metainfo.File, @ptrCast(@alignCast(transport)))[0..1];
    try std.testing.expectError(
        error.BufferOverlap,
        fetch(testing_io, aliased, fixture.plan(), buffers, options),
    );
    var plan = fixture.plan();
    plan.layers = @as([*]bundle.Layer, @ptrCast(@alignCast(transport)))[0..1];
    try std.testing.expectError(
        error.BufferOverlap,
        fetch(testing_io, torrent, plan, buffers, options),
    );
    options.address = try Io.net.IpAddress.parseLiteral("[fe80::1]:1");
    try std.testing.expectError(
        error.ScopedAddressUnsupported,
        fetch(testing_io, torrent, fixture.plan(), buffers, options),
    );
}

test "v2 layers uTP: IPv6 authenticates proofs and retains corruption isolation" {
    try test_utp_layers(false, true);
    try test_utp_layers(true, true);
}

test "v2 layers transport fallback: TCP refusal reaches authenticated uTP proofs" {
    try run_utp_layer_case(.{ .fallback = true });
}

test "v2 layers transport fallback: IPv6 proof authentication and corruption isolation" {
    try run_utp_layer_case(.{ .fallback = true, .ipv6 = true });
    try run_utp_layer_case(.{ .fallback = true, .corrupt = true });
    try run_utp_layer_case(.{ .fallback = true, .corrupt = true, .ipv6 = true });
}

const StalledLayerPeer = struct {
    io: Io,
    server: *Io.net.Server,
    info_hash: [20]u8,
    peer_id: [20]u8 = undefined,
    closed: *std.atomic.Value(bool),
    reject_hashes: bool = false,

    fn serve(self: *StalledLayerPeer) !void {
        const timeout = tcp.bounded_timeout(self.io, .none, 2000);
        const remote = try connect.accept(self.io, self.server, timeout);
        defer remote.close(self.io);
        var frame: [128]u8 = undefined;
        const channel: tcp.Channel = .{
            .network = .{ .io = self.io, .stream = remote, .timeout = timeout },
            .frame = &frame,
            .layout = .{ .piece_count = 0, .piece_length_bytes = 1, .last_piece_length_bytes = 0 },
        };
        self.peer_id = (try channel.accept_handshake(.{
            .info_hash = self.info_hash,
            .peer_id = @splat(0x62),
        }, null)).peer_id;
        const request = (try wire.decode(try channel.receive_frame())).request;
        if (self.reject_hashes)
            try channel.write_all(try wire.encode(.{ .reject = request }, &frame));
        var byte: [1]u8 = undefined;
        try std.testing.expectEqual(@as(usize, 0), try channel.read_some(&byte, timeout));
        self.closed.store(true, .release);
        try remote.shutdown(self.io, .send);
    }
};

fn layers_stalled_case(options: struct {
    ipv6: bool,
    reject_hashes: bool = false,
    corrupt: bool = false,
    fallback: bool = true,
}) !void {
    var runtime: @import("../io/runtime.zig").Runtime = undefined;
    try runtime.init();
    defer runtime.deinit();
    const io = runtime.io();
    const TransportBuffers = struct { client: utp.Workspace, server: utp.Workspace };
    const buffers = try std.testing.allocator.create(TransportBuffers);
    defer std.testing.allocator.destroy(buffers);
    const address: Io.net.IpAddress = if (options.ipv6) .{ .ip6 = .loopback(0) } else .{
        .ip4 = .loopback(0),
    };
    var server = try @import("../net/tcp_listener.zig").listen(io, .{ .address = address });
    defer server.deinit(io);
    var listener = try utp.Listener.init(io, .{
        .address = server.socket.address,
        .timeout_ms = 2000,
    });
    defer listener.deinit();
    var source: Fixture = .{};
    var destination: Fixture = .{};
    const torrent = try destination.torrent();
    var closed: std.atomic.Value(bool) = .init(false);
    var stalled: StalledLayerPeer = .{
        .io = io,
        .server = &server,
        .info_hash = torrent.info_hash[0..20].*,
        .closed = &closed,
        .reject_hashes = options.reject_hashes,
    };
    var identity: [20]u8 = undefined;
    var peer: UtpLayerPeer = .{
        .listener = &listener,
        .workspace = &buffers.server,
        .fixture = &source,
        .corrupt = options.corrupt,
        .observed_peer_id = &identity,
        .tcp_closed = &closed,
    };
    var first = try io.concurrent(StalledLayerPeer.serve, .{&stalled});
    defer first.cancel(io) catch {};
    var second = try io.concurrent(UtpLayerPeer.serve, .{&peer});
    defer second.cancel(io) catch {};
    const result = fetch(io, torrent, destination.plan(), .{
        .hashes = &destination.hashes,
        .incoming = &destination.frame,
        .outgoing = &destination.output,
    }, .{
        .transport_fallback = options.fallback,
        .utp_workspace = &buffers.client,
        .address = listener.address,
        .timeout_ms = 1000,
    });
    const failure: ?anyerror = if (!options.fallback)
        error.HashRequestRejected
    else if (options.corrupt) error.MerkleRootMismatch else null;
    try expect_layer_result(result, &source, &destination, failure);
    try first.await(io);
    if (!options.fallback) return;
    try second.await(io);
    try std.testing.expect(closed.load(.acquire));
    try std.testing.expectEqualSlices(u8, &stalled.peer_id, &identity);
}

fn expect_layer_result(
    result: anyerror!void,
    source: *const Fixture,
    destination: *const Fixture,
    failure: ?anyerror,
) !void {
    if (failure) |expected| {
        try std.testing.expectError(expected, result);
        for (destination.hashes) |byte| try std.testing.expectEqual(@as(u8, 0xa5), byte);
    } else {
        try result;
        try std.testing.expectEqualSlices(u8, source.source[32..], destination.hashes[0..160]);
        for (destination.hashes[160..]) |byte| try std.testing.expectEqual(@as(u8, 0xa5), byte);
    }
}

test "v2 layers transport fallback: stalled proof TCP closes before identity reaches uTP" {
    try layers_stalled_case(.{ .ipv6 = false });
    try layers_stalled_case(.{ .ipv6 = true });
}

test "v2 layers transport fallback: rejected TCP proof tries authenticated uTP" {
    try layers_stalled_case(.{ .ipv6 = false, .reject_hashes = true });
    try layers_stalled_case(.{ .ipv6 = true, .reject_hashes = true });
}

test "v2 layers transport fallback: rejection retains explicit TCP and corrupt alternate failures" {
    try layers_stalled_case(.{ .ipv6 = false, .reject_hashes = true, .fallback = false });
    try layers_stalled_case(.{ .ipv6 = true, .reject_hashes = true, .fallback = false });
    try layers_stalled_case(.{ .ipv6 = false, .reject_hashes = true, .corrupt = true });
    try layers_stalled_case(.{ .ipv6 = true, .reject_hashes = true, .corrupt = true });
}
