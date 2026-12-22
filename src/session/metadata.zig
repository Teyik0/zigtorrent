const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const utp_address = @import("../net/utp/address.zig");
const Io = std.Io;
const bencode = @import("../bencode.zig");
const tcp = @import("../net/tcp.zig");
const seed = @import("seed.zig");
const peer_failure = @import("../net/peer_failure.zig");
const transport_attempt = @import("../net/transport_attempt.zig");
const tcp_deadline = @import("../net/tcp_deadline.zig");
const tcp_peer = @import("../net/tcp_peer.zig");
const mse = @import("../net/mse/root.zig");
const proxy = @import("../net/proxy/root.zig");
const ip_filter_module = @import("../net/ip_filter_controller.zig");
const utp = @import("../net/utp/stream.zig");
const utp_relay = @import("swarm_utp_relay.zig");
const handshake = @import("../peer/handshake.zig");
const extension = @import("../peer/extension.zig");
const metadata = @import("../peer/metadata.zig");
const wire = @import("../peer/message.zig");

pub const frames_max = 4096;
pub const local_metadata_id = 1;
const initial_layout = wire.Layout{
    .piece_count = 0,
    .piece_length_bytes = 1,
    .last_piece_length_bytes = 0,
};

pub const Workspace = struct {
    bytes: [metadata.metadata_bytes_max]u8,
    received: [metadata.metadata_bytes_max / metadata.block_bytes]bool,
    nodes: [65536]bencode.Node,
    frame: [wire.extension_bytes_max + 6]u8,
    encryption: mse.duplex.Duplex,
};

pub const Options = struct {
    peer_filter: ?*ip_filter_module.Controller = null,
    encryption: mse.policy.Settings = .{},
    proxy: ?proxy.Config = null,
    transport: tcp.Transport = .tcp,
    transport_fallback: bool = false,
    utp_workspace: ?*utp.Workspace = null,
    address: Io.net.IpAddress,
    info_hash: [20]u8,
    hybrid_info_hash_v1: ?[20]u8 = null,
    allow_v2_upgrade: bool = false,
    timeout_ms: u32 = 30000,
    peer_id: ?[20]u8 = null,
    deadline: ?Io.Clock.Timestamp = null,
    memory: ?metadata.Memory = null,
    ssl_route: ?@import("ssl_torrents.zig").PeerRoute = null,
    utp_relay: ?*@import("../net/utp/multiplexer.zig").Multiplexer = null,
};

pub const V2Options = struct {
    peer_filter: ?*ip_filter_module.Controller = null,
    encryption: mse.policy.Settings = .{},
    proxy: ?proxy.Config = null,
    transport: tcp.Transport = .tcp,
    transport_fallback: bool = false,
    utp_workspace: ?*utp.Workspace = null,
    address: Io.net.IpAddress,
    info_hash: [32]u8,
    info_hash_v1: ?[20]u8 = null,
    timeout_ms: u32 = 30000,
    peer_id: ?[20]u8 = null,
    deadline: ?Io.Clock.Timestamp = null,
    memory: ?metadata.Memory = null,
};

pub fn fetch(io: Io, options: Options, workspace: *Workspace) ![]const u8 {
    return fetch_with_hash(io, options, null, workspace);
}

pub fn fetch_v2(io: Io, options: V2Options, workspace: *Workspace) ![]const u8 {
    return fetch_with_hash(io, .{
        .peer_filter = options.peer_filter,
        .encryption = options.encryption,
        .proxy = options.proxy,
        .transport = options.transport,
        .transport_fallback = options.transport_fallback,
        .utp_workspace = options.utp_workspace,
        .address = options.address,
        .info_hash = options.info_hash[0..20].*,
        .hybrid_info_hash_v1 = options.info_hash_v1,
        .timeout_ms = options.timeout_ms,
        .peer_id = options.peer_id,
        .deadline = options.deadline,
        .memory = options.memory,
    }, options.info_hash, workspace);
}

const AttemptDeadlines = transport_attempt.Deadlines;

fn fetch_with_hash(
    io: Io,
    options: Options,
    info_hash_v2: ?[32]u8,
    workspace: *Workspace,
) ![]const u8 {
    const timeout = try operation_timeout(io, options, workspace);
    if (!options.transport_fallback) return fetch_attempt(io, options, info_hash_v2, workspace, .{
        .operation = timeout,
        .finish = timeout,
    });
    var attempt = options;
    attempt.transport_fallback = false;
    attempt.timeout_ms = @min(options.timeout_ms, 3000);
    if (attempt.peer_id == null) {
        attempt.peer_id = try seed.local_peer_id(io);
    }
    return fetch_attempt(io, attempt, info_hash_v2, workspace, .{
        .operation = try transport_attempt.timeout(io, timeout, .initial),
        .finish = timeout,
    }) catch |err| {
        if (!peer_failure.transport_retryable(err)) return err;
        attempt.transport = if (options.transport == .tcp) .utp else .tcp;
        return fetch_attempt(io, attempt, info_hash_v2, workspace, .{
            .operation = try transport_attempt.timeout(io, timeout, .alternate),
            .finish = timeout,
        });
    };
}

fn operation_timeout(io: Io, options: Options, workspace: *Workspace) !Io.Timeout {
    if (options.timeout_ms == 0) return error.InvalidTimeout;
    if (options.transport == .utp or options.transport_fallback) {
        try utp_address.validate_peer(options.address);
        const transport = options.utp_workspace orelse return error.InvalidBuffers;
        if (overlap(std.mem.asBytes(transport), std.mem.asBytes(workspace)))
            return error.BufferOverlap;
    }
    return if (options.deadline) |timestamp|
        .{ .deadline = timestamp }
    else
        (Io.Timeout{ .duration = .{
            .clock = .awake,
            .raw = .fromMilliseconds(options.timeout_ms),
        } }).toDeadline(io);
}

fn fetch_attempt(
    io: Io,
    options: Options,
    info_hash_v2: ?[32]u8,
    workspace: *Workspace,
    deadlines: AttemptDeadlines,
) ![]const u8 {
    var connection = try Connection.open(io, options, deadlines, &workspace.encryption);
    defer connection.close(io);
    const channel = connection.channel(io, deadlines.operation, &workspace.frame);
    defer finish_best_effort(io, channel, deadlines.finish);
    const peer_id = options.peer_id orelse try seed.local_peer_id(io);
    var reserved: [8]u8 = @splat(0);
    reserved[5] = 0x10;
    const upgrade = options.allow_v2_upgrade and info_hash_v2 == null;
    if (info_hash_v2 != null) reserved[7] |= 0x10;
    const hello: handshake.Handshake = .{
        .reserved = reserved,
        .info_hash = options.info_hash,
        .peer_id = peer_id,
    };
    const remote = if (upgrade)
        try exchange_deferred_handshake(channel, hello)
    else
        try channel.exchange_handshake_features(hello);
    if (!handshake.supports_extensions(remote.reserved)) return error.ExtensionsUnsupported;
    const info = try exchange_with_hash(channel, .{
        .info_hash = options.info_hash,
        .info_hash_v1 = if (info_hash_v2 != null) options.hybrid_info_hash_v1 else null,
        .info_hash_v2 = info_hash_v2,
        .memory = options.memory,
    }, workspace);
    const nodes = if (options.memory) |memory| memory.nodes else &workspace.nodes;
    if (upgrade and !std.mem.eql(u8, &remote.info_hash, &options.info_hash))
        try authenticate_upgrade(info, remote.info_hash, nodes);
    return info;
}

fn overlap(left: []const u8, right: []const u8) bool {
    if (left.len == 0 or right.len == 0) return false;
    const left_start = @intFromPtr(left.ptr);
    const right_start = @intFromPtr(right.ptr);
    return if (left_start <= right_start)
        right_start - left_start < left.len
    else
        left_start - right_start < right.len;
}

const Connection = union(tcp.Transport) {
    tcp: tcp_peer.Connection,
    utp: tcp_peer.UtpLink,

    fn open(
        io: Io,
        options: Options,
        deadlines: AttemptDeadlines,
        encryption: *mse.duplex.Duplex,
    ) !Connection {
        if (options.ssl_route) |route| return .{ .tcp = try route.connect(io, .{
            .address = options.address,
            .timeout = deadlines.operation,
            .peer_filter = options.peer_filter,
        }) };
        const settings = tcp_peer.encryption_for(
            options.encryption,
            options.info_hash,
            encryption,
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
        deadlines: AttemptDeadlines,
        settings: ?tcp_peer.Encryption,
    ) !tcp_peer.UtpLink {
        if (options.peer_filter) |filter| try filter.require_peer(io, options.address);
        try @import("swarm.zig").require_utp_dial(options.proxy, options.utp_relay);
        try utp_address.validate_peer(options.address);
        const workspace = options.utp_workspace orelse return error.InvalidBuffers;
        const hard_finish_us = std.math.maxInt(u64);
        if (options.utp_relay) |relay| return open_relayed_utp(io, relay, options, .{
            .address = options.address,
            .timeout_ms = options.timeout_ms,
            .finish_us = try utp.timeout_finish_us(io, deadlines.finish, hard_finish_us),
        }, .{ .settings = settings, .timeout = deadlines.operation, .workspace = workspace });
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

    const RelayedSecurity = struct {
        settings: ?tcp_peer.Encryption,
        timeout: Io.Timeout,
        workspace: *utp.Workspace,
    };

    fn open_relayed_utp(
        io: Io,
        relay: *@import("../net/utp/multiplexer.zig").Multiplexer,
        options: Options,
        dial: utp_relay.Dial,
        security: RelayedSecurity,
    ) !tcp_peer.UtpLink {
        var link: tcp_peer.UtpLink = .{
            .stream = try utp_relay.dial(io, relay, dial, security.workspace),
        };
        const outcome = tcp_peer.secure_utp(io, &link.stream, .{
            .encryption = security.settings,
            .address = options.address,
            .timeout = security.timeout,
        }) catch |err| {
            link.stream.abandon();
            return err;
        };
        switch (outcome) {
            .plaintext => {},
            .encrypted => |state| link.encryption = state,
            .retry_plaintext => {
                link.stream.abandon();
                link.stream = try utp_relay.dial(io, relay, dial, security.workspace);
            },
        }
        return link;
    }

    fn channel(self: *Connection, io: Io, timeout: Io.Timeout, frame: []u8) tcp.Channel {
        var result: tcp.Channel = .{ .frame = frame, .layout = initial_layout };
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
    const bounded = tcp.bounded_timeout(io, timeout, 25);
    var closing = channel;
    closing.set_timeout(timeout);
    closing.finish_or_abort(bounded) catch {};
}

fn acknowledge_tcp_finish(io: Io, channel: tcp.Channel, observed: *bool) !void {
    var bytes: [32]u8 = undefined;
    if (try channel.read_some(&bytes, .none) != 0) return error.TestUnexpectedResult;
    observed.* = true;
    const network = channel.network orelse return error.NoTransport;
    try network.stream.shutdown(io, .send);
}

test "metadata TCP: finish waits for remote EOF observation before identity reuse" {
    const io = testing_io;
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    const timeout = tcp.bounded_timeout(io, .none, 2000);
    const client = try tcp_deadline.connect(io, server.socket.address, timeout);
    defer client.close(io);
    const remote = try tcp_deadline.accept(io, &server, timeout);
    defer remote.close(io);
    var client_frame: [32]u8 = undefined;
    var remote_frame: [32]u8 = undefined;
    const channel: tcp.Channel = .{
        .network = .{ .io = io, .stream = client, .timeout = timeout },
        .frame = &client_frame,
        .layout = initial_layout,
    };
    const remote_channel: tcp.Channel = .{
        .network = .{ .io = io, .stream = remote, .timeout = timeout },
        .frame = &remote_frame,
        .layout = initial_layout,
    };
    var observed = false;
    var future = try io.concurrent(acknowledge_tcp_finish, .{ io, remote_channel, &observed });
    defer _ = future.cancel(io) catch {};
    finish_best_effort(io, channel, timeout);
    try future.await(io);
    try std.testing.expect(observed);
    var byte: [1]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 0), try channel.read_some(&byte, timeout));
}

fn exchange_deferred_handshake(
    channel: tcp.Channel,
    value: handshake.Handshake,
) !handshake.Handshake {
    var bytes: [handshake.handshake_bytes_len]u8 = undefined;
    try channel.write_all(try handshake.encode_handshake(value, &bytes));
    try channel.read_all(&bytes);
    const expected: handshake.Expected = .{ .info_hash = value.info_hash };
    const decoded = handshake.decode_handshake(&bytes, expected) catch |err| {
        if (err != error.InfoHashMismatch) return err;
        return .{
            .reserved = bytes[20..28].*,
            .info_hash = bytes[28..48].*,
            .peer_id = bytes[48..68].*,
        };
    };
    return decoded.handshake;
}

fn authenticate_upgrade(info: []const u8, observed: [20]u8, nodes: []bencode.Node) !void {
    const tree = try bencode.parse_with_buffer(info, nodes, .{
        .dict_keys_max = bencode.dict_keys_limit,
    });
    const root = tree.root() orelse return error.InfoHashMismatch;
    if (root.data != .dict) return error.InfoHashMismatch;
    const version_index = tree.get(tree.root_index, "meta version") orelse
        return error.InfoHashMismatch;
    const version = tree.get_node(version_index) orelse return error.InfoHashMismatch;
    if (version.data != .integer or version.data.integer != 2) return error.InfoHashMismatch;
    const pieces_index = tree.get(tree.root_index, "pieces") orelse return error.InfoHashMismatch;
    const pieces = tree.get_node(pieces_index) orelse return error.InfoHashMismatch;
    if (pieces.data != .string or
        (pieces.data.string.end - pieces.data.string.start) % 20 != 0)
        return error.InfoHashMismatch;
    const files = tree.get(tree.root_index, "files");
    const length = tree.get(tree.root_index, "length");
    if ((files == null) == (length == null)) return error.InfoHashMismatch;
    const layout = tree.get_node(files orelse length.?) orelse return error.InfoHashMismatch;
    if (files != null) {
        if (layout.data != .list) return error.InfoHashMismatch;
    } else if (layout.data != .integer or layout.data.integer < 0) return error.InfoHashMismatch;
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(info, &hash, .{});
    if (!std.mem.eql(u8, hash[0..20], &observed)) return error.InfoHashMismatch;
}

pub fn exchange(channel: tcp.Channel, info_hash: [20]u8, workspace: *Workspace) ![]const u8 {
    return exchange_with_hash(channel, .{ .info_hash = info_hash }, workspace);
}

pub fn exchange_v2(channel: tcp.Channel, info_hash: [32]u8, workspace: *Workspace) ![]const u8 {
    return exchange_with_hash(channel, .{
        .info_hash = info_hash[0..20].*,
        .info_hash_v2 = info_hash,
    }, workspace);
}

const Hashes = struct {
    info_hash: [20]u8,
    info_hash_v1: ?[20]u8 = null,
    info_hash_v2: ?[32]u8 = null,
    memory: ?metadata.Memory = null,
};

fn exchange_with_hash(
    channel: tcp.Channel,
    hashes: Hashes,
    workspace: *Workspace,
) ![]const u8 {
    var output: [128]u8 = undefined;
    const hello = try extension.encode_handshake(.{ .metadata_id = local_metadata_id }, &output);
    try channel.send(.{ .extended = .{ .id = 0, .payload = hello } });
    var transfer = Transfer{
        .channel = channel,
        .info_hash = hashes.info_hash,
        .info_hash_v1 = hashes.info_hash_v1,
        .info_hash_v2 = hashes.info_hash_v2,
        .workspace = workspace,
        .memory = hashes.memory,
    };
    for (0..frames_max) |_| {
        const frame = try channel.receive_frame();
        if (try extension_message(frame)) |message| try transfer.receive(message);
        if (transfer.assembler) |*assembler| {
            if (assembler.verified_bytes()) |bytes| return bytes;
            if (transfer.pending == null) try transfer.request_next(assembler);
        }
    }
    return error.MetadataFrameLimit;
}

fn extension_message(frame: []const u8) !?wire.Extended {
    if (frame.len == 4) return null;
    const length = frame.len - 4;
    switch (frame[4]) {
        0...3 => if (length != 1) return error.InvalidMessageLength,
        4 => if (length != 5) return error.InvalidMessageLength,
        5 => if (length > 1 + tcp.pieces_max / 8) return error.MessageTooLarge,
        20 => {
            if (length < 2) return error.InvalidMessageLength;
            return .{ .id = frame[5], .payload = frame[6..] };
        },
        else => return error.UnexpectedPeerMessage,
    }
    return null;
}

const AssemblerSize = struct { size: u32, buffers: metadata.Buffers };

fn assembler_for(
    info_hash: [20]u8,
    info_hash_v1: ?[20]u8,
    info_hash_v2: ?[32]u8,
    options: AssemblerSize,
) !metadata.Assembler {
    const hash_v2 = info_hash_v2 orelse
        return metadata.Assembler.init(options.size, info_hash, options.buffers);
    const hash_v1 = info_hash_v1 orelse
        return metadata.Assembler.init_v2(options.size, hash_v2, options.buffers);
    return metadata.Assembler.init_hybrid(options.size, hash_v1, hash_v2, options.buffers);
}

test "metadata session: hybrid magnets verify both v1 and v2 info hashes" {
    var bytes: [64]u8 = undefined;
    var received: [1]bool = undefined;
    const buffers: metadata.Buffers = .{ .bytes = &bytes, .received = &received };
    const hash_v2: [32]u8 = @splat(2);
    const hybrid = try assembler_for(hash_v2[0..20].*, @splat(1), hash_v2, .{
        .size = 8,
        .buffers = buffers,
    });
    try std.testing.expect(hybrid.verify_sha1);
    try std.testing.expectEqualSlices(u8, &@as([20]u8, @splat(1)), &hybrid.expected_hash);
    try std.testing.expectEqualSlices(u8, &hash_v2, &hybrid.expected_hash_v2.?);
    const pure = try assembler_for(hash_v2[0..20].*, null, hash_v2, .{
        .size = 8,
        .buffers = buffers,
    });
    try std.testing.expect(!pure.verify_sha1);
    const v1 = try assembler_for(@splat(3), @splat(1), null, .{ .size = 8, .buffers = buffers });
    try std.testing.expect(v1.verify_sha1 and v1.expected_hash_v2 == null);
    try std.testing.expectEqualSlices(u8, &@as([20]u8, @splat(3)), &v1.expected_hash);
}

const Transfer = struct {
    channel: tcp.Channel,
    info_hash: [20]u8,
    info_hash_v1: ?[20]u8 = null,
    info_hash_v2: ?[32]u8 = null,
    workspace: *Workspace,
    memory: ?metadata.Memory = null,
    remote: extension.State = .{},
    assembler: ?metadata.Assembler = null,
    pending: ?u32 = null,

    fn nodes(self: *Transfer) []bencode.Node {
        if (self.memory) |memory| return memory.nodes;
        return &self.workspace.nodes;
    }

    fn receive(self: *Transfer, message: wire.Extended) !void {
        if (message.id == 0) return self.apply_handshake(message.payload);
        if (message.id != local_metadata_id) return;
        if (self.remote.metadata_id == 0) return error.MetadataNotNegotiated;
        switch (try metadata.decode(message.payload, self.nodes())) {
            .request => |piece| try self.send(.{ .reject = piece }),
            .reject => |piece| {
                if (self.pending != piece) return error.UnsolicitedMetadata;
                return error.MetadataRejected;
            },
            .data => |data| {
                if (self.pending != data.piece) return error.UnsolicitedMetadata;
                const assembler = if (self.assembler) |*value| value else {
                    return error.MetadataNotNegotiated;
                };
                _ = try assembler.accept(data, self.nodes());
                self.pending = null;
            },
            .unknown => {},
        }
    }

    fn apply_handshake(self: *Transfer, payload: []const u8) !void {
        try self.remote.apply(payload, self.nodes());
        if (self.assembler) |assembler| {
            if (self.remote.metadata_id == 0) return error.MetadataDisabled;
            const size: u32 = @intCast(assembler.bytes.len);
            if (self.remote.metadata_size != size) return error.SizeMismatch;
            return;
        }
        if (self.remote.metadata_id == 0) return;
        const size = self.remote.metadata_size orelse return;
        const buffers: metadata.Buffers = if (self.memory) |memory| memory.buffers() else .{
            .bytes = &self.workspace.bytes,
            .received = &self.workspace.received,
        };
        self.assembler = try assembler_for(self.info_hash, self.info_hash_v1, self.info_hash_v2, .{
            .size = size,
            .buffers = buffers,
        });
    }

    fn request_next(self: *Transfer, assembler: *const metadata.Assembler) !void {
        for (assembler.received, 0..) |received, index| {
            if (received) continue;
            const piece: u32 = @intCast(index);
            try self.send(.{ .request = piece });
            self.pending = piece;
            return;
        }
        return error.InvalidMetadataState;
    }

    fn send(self: *Transfer, message: metadata.Message) !void {
        var output: [metadata.header_bytes_max]u8 = undefined;
        const payload = try metadata.encode(message, &output);
        try self.channel.send(.{ .extended = .{
            .id = self.remote.metadata_id,
            .payload = payload,
        } });
    }
};

test "metadata: session preserves peer-local direction and rejects requests before verification" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var input: [512]u8 = undefined;
    var input_writer: Io.Writer = .fixed(&input);
    try append_frame(&input_writer, .{ .extended = .{
        .id = 0,
        .payload = "d1:md11:ut_metadatai7ee13:metadata_sizei2ee",
    } });
    try append_frame(&input_writer, .{ .extended = .{
        .id = local_metadata_id,
        .payload = "d8:msg_typei0e5:piecei0ee",
    } });
    try append_frame(&input_writer, .{ .extended = .{
        .id = 0,
        .payload = "d1:md11:ut_metadatai9eee",
    } });
    try append_frame(&input_writer, .{ .extended = .{
        .id = local_metadata_id,
        .payload = "d8:msg_typei1e5:piecei0e10:total_sizei2eede",
    } });
    var reader: Io.Reader = .fixed(input_writer.buffered());
    var output: [512]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash("de", &hash, .{});
    try std.testing.expectEqualStrings("de", try exchange(.{
        .reader = &reader,
        .writer = &writer,
        .frame = &workspace.frame,
        .layout = initial_layout,
    }, hash, workspace));
    var sent: Io.Reader = .fixed(writer.buffered());
    const replies = tcp.Channel{
        .reader = &sent,
        .frame = &workspace.frame,
        .layout = initial_layout,
    };
    const hello = (try replies.receive()).extended;
    try std.testing.expectEqual(@as(u8, 0), hello.id);
    var remote: extension.State = .{};
    try remote.apply(hello.payload, &workspace.nodes);
    try std.testing.expectEqual(@as(u8, local_metadata_id), remote.metadata_id);
    const request = (try replies.receive()).extended;
    try std.testing.expectEqual(@as(u8, 7), request.id);
    try std.testing.expect((try metadata.decode(request.payload, &workspace.nodes)) == .request);
    const rejection = (try replies.receive()).extended;
    try std.testing.expectEqual(@as(u8, 7), rejection.id);
    try std.testing.expect((try metadata.decode(rejection.payload, &workspace.nodes)) == .reject);
    try std.testing.expectError(error.EndOfStream, replies.receive());
}

fn append_frame(writer: *Io.Writer, message: wire.Message) !void {
    var frame: [512]u8 = undefined;
    try writer.writeAll(try wire.encode(message, initial_layout, &frame));
}

test "metadata: session bounds noise and validates frames without assuming an unknown layout" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var keepalives: [4 * frames_max]u8 = @splat(0);
    var reader: Io.Reader = .fixed(&keepalives);
    var output: [128]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    try std.testing.expectError(error.MetadataFrameLimit, exchange(.{
        .reader = &reader,
        .writer = &writer,
        .frame = &workspace.frame,
        .layout = initial_layout,
    }, @splat(0), workspace));
    try std.testing.expectError(
        error.InvalidMessageLength,
        extension_message("\x00\x00\x00\x01\x14"),
    );
    try std.testing.expectError(
        error.InvalidMessageLength,
        extension_message("\x00\x00\x00\x02\x01\x00"),
    );
    try std.testing.expectError(
        error.UnexpectedPeerMessage,
        extension_message("\x00\x00\x00\x01\x07"),
    );
    try std.testing.expect((try extension_message("\x00\x00\x00\x05\x04abcd")) == null);
    try std.testing.expect((try extension_message("\x00\x00\x00\x02\x05\xff")) == null);
}

test "metadata: fuzz bounded session transcripts" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    try std.testing.fuzz(workspace, fuzz_transcripts, .{});
}

fn fuzz_transcripts(workspace: *Workspace, smith: *std.testing.Smith) !void {
    var input: [2048]u8 = undefined;
    var input_writer: Io.Writer = .fixed(&input);
    try append_frame(&input_writer, .{ .extended = .{
        .id = 0,
        .payload = "d1:md11:ut_metadatai7ee13:metadata_sizei2ee",
    } });
    for (0..smith.index(9)) |_| {
        var frame: [132]u8 = undefined;
        const length = smith.index(129);
        std.mem.writeInt(u32, frame[0..4], @intCast(length), .big);
        for (frame[4..][0..length]) |*byte| byte.* = smith.value(u8);
        if (length > 1 and smith.value(bool)) {
            frame[4] = 20;
            frame[5] = @intFromBool(smith.value(bool));
        }
        try input_writer.writeAll(frame[0 .. 4 + length]);
    }
    try append_frame(&input_writer, .{ .extended = .{
        .id = local_metadata_id,
        .payload = "d8:msg_typei1e5:piecei0e10:total_sizei2eede",
    } });
    var reader: Io.Reader = .fixed(input_writer.buffered());
    var output: [2048]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash("de", &hash, .{});
    const bytes = exchange(.{
        .reader = &reader,
        .writer = &writer,
        .frame = &workspace.frame,
        .layout = initial_layout,
    }, hash, workspace) catch return;
    try std.testing.expectEqualStrings("de", bytes);
}

test "metadata: v2 session keeps directional negotiation and rejects truncated hash identity" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var input: [512]u8 = undefined;
    var input_writer: Io.Writer = .fixed(&input);
    try append_frame(&input_writer, .{ .extended = .{
        .id = 0,
        .payload = "d1:md11:ut_metadatai7ee13:metadata_sizei2ee",
    } });
    try append_frame(&input_writer, .{ .extended = .{
        .id = local_metadata_id,
        .payload = "d8:msg_typei1e5:piecei0e10:total_sizei2eede",
    } });
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash("de", &hash, .{});
    var output: [512]u8 = undefined;
    var reader: Io.Reader = .fixed(input_writer.buffered());
    var writer: Io.Writer = .fixed(&output);
    const channel: tcp.Channel = .{
        .reader = &reader,
        .writer = &writer,
        .frame = &workspace.frame,
        .layout = initial_layout,
    };
    try std.testing.expectEqualStrings("de", try exchange_v2(channel, hash, workspace));
    var sent: Io.Reader = .fixed(writer.buffered());
    const replies = tcp.Channel{
        .reader = &sent,
        .frame = &workspace.frame,
        .layout = initial_layout,
    };
    try std.testing.expectEqual(@as(u8, 0), (try replies.receive()).extended.id);
    const request = (try replies.receive()).extended;
    try std.testing.expectEqual(@as(u8, 7), request.id);
    try std.testing.expect((try metadata.decode(request.payload, &workspace.nodes)) == .request);
    hash[31] ^= 1;
    reader = .fixed(input_writer.buffered());
    writer = .fixed(&output);
    try std.testing.expectError(error.HashMismatch, exchange_v2(channel, hash, workspace));
    var noise: [4 * frames_max]u8 = @splat(0);
    reader = .fixed(&noise);
    writer = .fixed(&output);
    try std.testing.expectError(error.MetadataFrameLimit, exchange_v2(channel, hash, workspace));
}

const upgrade_info = "d9:file treed1:ad0:d6:lengthi0eeee" ++
    "5:filesld6:lengthi0e4:pathl1:aeee12:meta versioni2e4:name1:t" ++
    "12:piece lengthi16384e6:pieces0:e";
const pure_v2_info = "d9:file treed1:ad0:d6:lengthi0eeee" ++
    "12:meta versioni2e4:name1:t12:piece lengthi16384ee";
const UpgradeMode = enum {
    valid,
    unmarked,
    wrong_prefix,
    pure_v2,
    no_extensions,
    strict,
    silent,
    corrupt,
};

const UpgradePeer = struct {
    server: *Io.net.Server,
    mode: UpgradeMode,
    info: []const u8,
    requests: u32 = 0,
    known_v2: bool = false,

    fn serve(self: *UpgradePeer) !void {
        const io = testing_io;
        const timeout = (Io.Timeout{ .duration = .{
            .clock = .awake,
            .raw = .fromMilliseconds(2000),
        } }).toDeadline(io);
        const stream = try tcp_deadline.accept(io, self.server, timeout);
        defer stream.close(io);
        if (self.mode == .silent) return io.sleep(.fromMilliseconds(2000), .awake);
        var frame: [4096]u8 = undefined;
        const channel: tcp.Channel = .{
            .network = .{ .io = io, .stream = stream, .timeout = timeout },
            .frame = &frame,
            .layout = initial_layout,
        };
        var sha1: [20]u8 = undefined;
        var sha256: [32]u8 = undefined;
        std.crypto.hash.Sha1.hash(self.info, &sha1, .{});
        std.crypto.hash.sha2.Sha256.hash(self.info, &sha256, .{});
        if (self.mode == .wrong_prefix or self.mode == .corrupt) sha256[19] ^= 1;
        var reserved: [8]u8 = @splat(0);
        reserved[7] = if (self.mode == .unmarked) 0 else 0x10;
        if (self.mode != .no_extensions) reserved[5] = 0x10;
        const remote = try exchange_deferred_handshake(channel, .{
            .reserved = reserved,
            .info_hash = sha256[0..20].*,
            .peer_id = @splat(7),
        });
        const expected_hash = if (self.known_v2) sha256[0..20] else &sha1;
        try std.testing.expectEqualSlices(u8, expected_hash, &remote.info_hash);
        try std.testing.expectEqual(self.known_v2, remote.reserved[7] & 0x10 != 0);
        if (self.mode == .strict or self.mode == .no_extensions) return;
        try self.serve_metadata(channel, sha1);
    }

    fn serve_metadata(self: *UpgradePeer, channel: tcp.Channel, hash: [20]u8) !void {
        const service_module = @import("../peer/metadata_service.zig");
        var nodes: [64]bencode.Node = undefined;
        var output: [512]u8 = undefined;
        var service = try service_module.Service.init(self.info, hash, &nodes);
        try channel.send(.{ .extended = .{
            .id = 0,
            .payload = try service.handshake(&output),
        } });
        for (0..4) |_| {
            const message = try channel.receive();
            if (message != .extended) return error.UnexpectedPeerMessage;
            const response = try service.receive(message.extended, .{
                .nodes = &nodes,
                .output = &output,
            }) orelse continue;
            self.requests += 1;
            if (self.mode == .corrupt) output[response.payload.len - 1] ^= 1;
            try channel.send(.{ .extended = response });
            return;
        }
        return error.MetadataFrameLimit;
    }
};

fn test_upgrade(mode: UpgradeMode, expected: ?anyerror) !void {
    const io = testing_io;
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    var peer: UpgradePeer = .{
        .server = &server,
        .mode = mode,
        .info = if (mode == .pure_v2) pure_v2_info else upgrade_info,
    };
    var future = try io.concurrent(UpgradePeer.serve, .{&peer});
    defer _ = future.cancel(io) catch {};
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(peer.info, &hash, .{});
    var options: Options = .{
        .address = .{ .ip4 = .loopback(server.socket.address.getPort()) },
        .info_hash = hash,
        .timeout_ms = if (mode == .silent) 50 else 1000,
    };
    if (mode != .strict) options.allow_v2_upgrade = true;
    const result = fetch(io, options, workspace);
    if (expected) |err| {
        try std.testing.expectError(err, result);
    } else try std.testing.expectEqualStrings(upgrade_info, try result);
    if (mode == .silent) {
        try std.testing.expectError(error.Canceled, future.cancel(io));
    } else {
        try future.await(io);
        const count: u32 = if (mode == .strict or mode == .no_extensions) 0 else 1;
        try std.testing.expectEqual(count, peer.requests);
    }
}

test "metadata upgrade: real TCP hybrid SHA1 authenticates before SHA256 handshake upgrade" {
    try test_upgrade(.valid, null);
    try test_upgrade(.unmarked, null);
}

test "metadata upgrade: wrong observed prefix and pure v2 fail after SHA1 metadata verification" {
    try test_upgrade(.wrong_prefix, error.InfoHashMismatch);
    try test_upgrade(.pure_v2, error.InfoHashMismatch);
    try test_upgrade(.corrupt, error.HashMismatch);
}

test "metadata upgrade: direct default stays strict and missing extensions starts no metadata" {
    try test_upgrade(.strict, error.InfoHashMismatch);
    try test_upgrade(.no_extensions, error.ExtensionsUnsupported);
}

test "metadata upgrade: deferred handshake retains deadline and joins canceled peer" {
    try test_upgrade(.silent, error.Timeout);
}

test "metadata upgrade: deferred handshake uses common channel and retains observed hash" {
    const wanted: [20]u8 = @splat(3);
    const observed: [20]u8 = @splat(5);
    var input: [handshake.handshake_bytes_len]u8 = undefined;
    _ = try handshake.encode_handshake(.{
        .info_hash = observed,
        .peer_id = @splat(7),
    }, &input);
    var reader: Io.Reader = .fixed(&input);
    var output: [handshake.handshake_bytes_len]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    var frame: [1]u8 = undefined;
    const remote = try exchange_deferred_handshake(.{
        .reader = &reader,
        .writer = &writer,
        .frame = &frame,
        .layout = initial_layout,
    }, .{ .info_hash = wanted, .peer_id = @splat(9) });
    try std.testing.expectEqualSlices(u8, &observed, &remote.info_hash);
    const sent = try handshake.decode_handshake(writer.buffered(), .{ .info_hash = wanted });
    try std.testing.expectEqualSlices(u8, &@as([20]u8, @splat(9)), &sent.handshake.peer_id);
}

const UtpMetadataPeer = struct {
    listener: *utp.Listener,
    workspace: *utp.Workspace,
    info: []const u8,
    upgrade: bool,
    known_v2: bool = false,
    corrupt: bool = false,
    requests: u32 = 0,
    observed_peer_id: ?*[20]u8 = null,
    tcp_closed: ?*const std.atomic.Value(bool) = null,
    encrypted: bool = false,
    duplex: mse.duplex.Duplex = undefined,

    fn serve(self: *UtpMetadataPeer) !void {
        var stream = try self.listener.accept(self.workspace);
        defer stream.deinit();
        var frame: [4096]u8 = undefined;
        var channel: tcp.Channel = .{
            .utp = &stream,
            .frame = &frame,
            .layout = initial_layout,
        };
        var sha1: [20]u8 = undefined;
        std.crypto.hash.Sha1.hash(self.info, &sha1, .{});
        if (self.encrypted) channel.encryption = try self.respond_rc4(&stream, sha1);
        var observed = sha1;
        if (self.upgrade or self.known_v2) {
            var sha256: [32]u8 = undefined;
            std.crypto.hash.sha2.Sha256.hash(self.info, &sha256, .{});
            observed = sha256[0..20].*;
        }
        var reserved: [8]u8 = @splat(0);
        reserved[5] = 0x10;
        const remote = try exchange_deferred_handshake(channel, .{
            .reserved = reserved,
            .info_hash = observed,
            .peer_id = @splat(8),
        });
        if (self.observed_peer_id) |identity| identity.* = remote.peer_id;
        if (self.tcp_closed) |closed| try std.testing.expect(closed.load(.acquire));
        const expected_hash = if (self.known_v2) observed else sha1;
        try std.testing.expectEqualSlices(u8, &expected_hash, &remote.info_hash);
        try std.testing.expectEqual(self.known_v2, remote.reserved[7] & 0x10 != 0);
        var service: UpgradePeer = .{
            .server = undefined,
            .mode = if (self.corrupt) .corrupt else .valid,
            .info = self.info,
        };
        try service.serve_metadata(channel, sha1);
        self.requests = service.requests;
    }

    fn respond_rc4(
        self: *UtpMetadataPeer,
        stream: *utp.Stream,
        info_hash: [20]u8,
    ) !*mse.duplex.Duplex {
        var context = info_hash;
        try mse.socket.respond_utp(self.listener.io, stream, .{
            .resolver = .{ .context = &context, .resolve = resolve_rc4 },
            .level = .rc4,
            .timeout = .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(2000) } },
        }, &self.duplex);
        try std.testing.expectEqual(mse.policy.Mode.rc4, self.duplex.mode);
        return &self.duplex;
    }

    fn resolve_rc4(context: *anyopaque, request: [20]u8) anyerror![20]u8 {
        const info_hash: *[20]u8 = @ptrCast(@alignCast(context));
        const expected = mse.cipher.hash("req2", info_hash, &.{});
        if (!std.mem.eql(u8, &request, &expected)) return error.UnknownTorrent;
        return info_hash.*;
    }
};

const UtpMetadataTest = struct {
    fallback: bool = false,
    ipv6: bool = false,
    upgrade: bool = false,
    corrupt: bool = false,
    known_v2: bool = false,
    forced_rc4: bool = false,
};

fn test_utp_metadata(config: UtpMetadataTest) !void {
    const Runtime = @import("../io/runtime.zig").Runtime;
    const runtime = try std.testing.allocator.create(Runtime);
    defer std.testing.allocator.destroy(runtime);
    try runtime.init();
    defer runtime.deinit();
    const io = runtime.io();
    const client = try std.testing.allocator.create(utp.Workspace);
    defer std.testing.allocator.destroy(client);
    const server = try std.testing.allocator.create(utp.Workspace);
    defer std.testing.allocator.destroy(server);
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var listener = try utp.Listener.init(io, .{
        .address = if (config.ipv6) .{ .ip6 = .loopback(0) } else .{ .ip4 = .loopback(0) },
        .timeout_ms = 2000,
    });
    defer listener.deinit();
    var peer: UtpMetadataPeer = .{
        .listener = &listener,
        .workspace = server,
        .info = if (config.known_v2) pure_v2_info else if (config.upgrade) upgrade_info else "de",
        .upgrade = config.upgrade,
        .known_v2 = config.known_v2,
        .corrupt = config.corrupt,
        .encrypted = config.forced_rc4,
    };
    const encryption: mse.policy.Settings = if (config.forced_rc4)
        .{ .out_policy = .forced, .in_policy = .forced, .allowed_level = .rc4 }
    else
        .{};
    var future = try io.concurrent(UtpMetadataPeer.serve, .{&peer});
    defer _ = future.cancel(io) catch {};
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(peer.info, &hash, .{});
    var sha256: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(peer.info, &sha256, .{});
    const result = if (config.known_v2) fetch_v2(io, .{
        .address = listener.address,
        .info_hash = sha256,
        .transport = if (config.fallback) .tcp else .utp,
        .transport_fallback = config.fallback,
        .utp_workspace = client,
        .timeout_ms = 1000,
        .encryption = encryption,
    }, workspace) else fetch(io, .{
        .address = listener.address,
        .info_hash = hash,
        .transport = if (config.fallback) .tcp else .utp,
        .transport_fallback = config.fallback,
        .utp_workspace = client,
        .timeout_ms = 1000,
        .allow_v2_upgrade = config.upgrade,
        .encryption = encryption,
    }, workspace);
    if (config.corrupt) {
        try std.testing.expectError(error.HashMismatch, result);
    } else try std.testing.expectEqualStrings(peer.info, try result);
    try future.await(io);
    try std.testing.expectEqual(@as(u32, 1), peer.requests);
}

test "metadata uTP: real UDP authenticates v1 and hybrid upgrade without TCP" {
    try test_utp_metadata(.{});
    try test_utp_metadata(.{ .upgrade = true });
}

test "metadata uTP: forced RC4 encrypts v1 hybrid and IPv6 metadata fetches" {
    try test_utp_metadata(.{ .forced_rc4 = true });
    try test_utp_metadata(.{ .forced_rc4 = true, .upgrade = true });
    try test_utp_metadata(.{ .forced_rc4 = true, .ipv6 = true });
    try test_utp_metadata(.{ .forced_rc4 = true, .corrupt = true });
}

test "metadata uTP: corrupted metadata preserves authentication error during close" {
    try test_utp_metadata(.{ .corrupt = true });
    try test_utp_metadata(.{ .upgrade = true, .corrupt = true });
}

test "metadata uTP: missing workspace and scoped IPv6 fail before network access" {
    const io = testing_io;
    try std.testing.expectError(error.InvalidBuffers, fetch(io, .{
        .transport = .utp,
        .address = .{ .ip4 = .loopback(1) },
        .info_hash = @splat(0),
    }, undefined));
    const transport = try std.testing.allocator.create(utp.Workspace);
    defer std.testing.allocator.destroy(transport);
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    try std.testing.expectError(error.ScopedAddressUnsupported, fetch(io, .{
        .transport = .utp,
        .utp_workspace = transport,
        .address = try Io.net.IpAddress.parseLiteral("[fe80::1]:1"),
        .info_hash = @splat(0),
    }, workspace));
}

test "metadata uTP: aliased transport workspace fails before socket creation" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const transport: *utp.Workspace = @ptrCast(@alignCast(workspace));
    try std.testing.expectError(error.BufferOverlap, fetch(testing_io, .{
        .transport = .utp,
        .utp_workspace = transport,
        .address = .{ .ip4 = .loopback(1) },
        .info_hash = @splat(0),
    }, workspace));
}

test "metadata: known v2 identity announces BEP52 over TCP" {
    const io = testing_io;
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    var peer: UpgradePeer = .{
        .server = &server,
        .mode = .valid,
        .info = pure_v2_info,
        .known_v2 = true,
    };
    var future = try io.concurrent(UpgradePeer.serve, .{&peer});
    defer _ = future.cancel(io) catch {};
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(peer.info, &hash, .{});
    try std.testing.expectEqualStrings(peer.info, try fetch_v2(io, .{
        .address = server.socket.address,
        .info_hash = hash,
        .timeout_ms = 1000,
    }, workspace));
    try future.await(io);
    try std.testing.expectEqual(@as(u32, 1), peer.requests);
}

test "metadata: known v2 identity announces BEP52 over UDP" {
    try test_utp_metadata(.{ .known_v2 = true });
    try test_utp_metadata(.{ .known_v2 = true, .corrupt = true });
}

test "metadata v2 uTP: missing and aliased workspace fail before network" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const options: V2Options = .{
        .address = .{ .ip4 = .loopback(1) },
        .info_hash = @splat(0),
        .transport = .utp,
    };
    try std.testing.expectError(error.InvalidBuffers, fetch_v2(testing_io, options, workspace));
    var aliased = options;
    aliased.utp_workspace = @ptrCast(@alignCast(workspace));
    try std.testing.expectError(error.BufferOverlap, fetch_v2(testing_io, aliased, workspace));
}

test "metadata uTP: IPv6 authenticates v1 hybrid upgrade and full v2 identities" {
    try test_utp_metadata(.{ .ipv6 = true });
    try test_utp_metadata(.{ .ipv6 = true, .upgrade = true });
    try test_utp_metadata(.{ .ipv6 = true, .known_v2 = true });
    try test_utp_metadata(.{ .ipv6 = true, .known_v2 = true, .corrupt = true });
}

test "metadata transport fallback: refused TCP reaches an authenticated uTP provider" {
    try test_utp_metadata(.{ .fallback = true });
}

test "metadata transport fallback: v1 hybrid full v2 IPv6 and corruption stay authenticated" {
    for ([_]bool{ false, true }) |ipv6| {
        try test_utp_metadata(.{ .fallback = true, .ipv6 = ipv6 });
        try test_utp_metadata(.{ .fallback = true, .ipv6 = ipv6, .upgrade = true });
        try test_utp_metadata(.{ .fallback = true, .ipv6 = ipv6, .known_v2 = true });
        try test_utp_metadata(.{ .fallback = true, .ipv6 = ipv6, .corrupt = true });
    }
}

const StalledMetadataPeer = struct {
    io: Io,
    server: *Io.net.Server,
    info_hash: [20]u8,
    peer_id: [20]u8 = undefined,
    closed: *std.atomic.Value(bool),

    fn serve(self: *StalledMetadataPeer) !void {
        const timeout = tcp.bounded_timeout(self.io, .none, 2000);
        const remote = try tcp_deadline.accept(self.io, self.server, timeout);
        defer remote.close(self.io);
        var frame: [128]u8 = undefined;
        const channel: tcp.Channel = .{
            .network = .{ .io = self.io, .stream = remote, .timeout = timeout },
            .frame = &frame,
            .layout = initial_layout,
        };
        var bytes: [68]u8 = undefined;
        try channel.read_all(&bytes);
        self.peer_id = (try handshake.decode_handshake(&bytes, .{
            .info_hash = self.info_hash,
        })).handshake.peer_id;
        var byte: [1]u8 = undefined;
        try std.testing.expectEqual(@as(usize, 0), try channel.read_some(&byte, timeout));
        self.closed.store(true, .release);
        try remote.shutdown(self.io, .send);
    }
};

fn metadata_stalled_case(ipv6: bool) !void {
    var runtime: @import("../io/runtime.zig").Runtime = undefined;
    try runtime.init();
    defer runtime.deinit();
    const io = runtime.io();
    const Buffers = struct { metadata: Workspace, client: utp.Workspace, server: utp.Workspace };
    const buffers = try std.testing.allocator.create(Buffers);
    defer std.testing.allocator.destroy(buffers);
    const address: Io.net.IpAddress = if (ipv6) .{ .ip6 = .loopback(0) } else .{
        .ip4 = .loopback(0),
    };
    var server = try @import("../net/tcp_listener.zig").listen(io, .{ .address = address });
    defer server.deinit(io);
    var listener = try utp.Listener.init(io, .{
        .address = server.socket.address,
        .timeout_ms = 2000,
    });
    defer listener.deinit();
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash("de", &hash, .{});
    var closed: std.atomic.Value(bool) = .init(false);
    var stalled: StalledMetadataPeer = .{
        .io = io,
        .server = &server,
        .info_hash = hash,
        .closed = &closed,
    };
    var identity: [20]u8 = undefined;
    var peer: UtpMetadataPeer = .{
        .listener = &listener,
        .workspace = &buffers.server,
        .info = "de",
        .upgrade = false,
        .observed_peer_id = &identity,
        .tcp_closed = &closed,
    };
    var first = try io.concurrent(StalledMetadataPeer.serve, .{&stalled});
    defer first.cancel(io) catch {};
    var second = try io.concurrent(UtpMetadataPeer.serve, .{&peer});
    defer second.cancel(io) catch {};
    const bytes = try fetch(io, .{
        .transport_fallback = true,
        .utp_workspace = &buffers.client,
        .address = listener.address,
        .info_hash = hash,
        .timeout_ms = 1000,
    }, &buffers.metadata);
    try std.testing.expectEqualStrings("de", bytes);
    try first.await(io);
    try second.await(io);
    try std.testing.expect(closed.load(.acquire));
    try std.testing.expectEqualSlices(u8, &stalled.peer_id, &identity);
}

test "metadata transport fallback: stalled TCP observes EOF before stable identity reaches uTP" {
    try metadata_stalled_case(false);
    try metadata_stalled_case(true);
}

test "metadata transport fallback: absent aliased and expired buffers fail before network" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var options: Options = .{
        .transport_fallback = true,
        .address = .{ .ip4 = .loopback(9) },
        .info_hash = @splat(0),
    };
    try std.testing.expectError(error.InvalidBuffers, fetch(testing_io, options, workspace));
    options.utp_workspace = @ptrCast(@alignCast(workspace));
    try std.testing.expectError(error.BufferOverlap, fetch(testing_io, options, workspace));
    const transport = try std.testing.allocator.create(utp.Workspace);
    defer std.testing.allocator.destroy(transport);
    options.utp_workspace = transport;
    options.deadline = .{ .clock = .awake, .raw = .zero };
    try std.testing.expectError(error.Timeout, fetch(testing_io, options, workspace));
    options.timeout_ms = 0;
    try std.testing.expectError(error.InvalidTimeout, fetch(testing_io, options, workspace));
}

const LargeMetadataPeer = struct {
    server: *Io.net.Server,
    info: []const u8,
    frame: []u8,
    blocks_served: u32 = 0,

    fn serve(self: *LargeMetadataPeer) !void {
        const io = testing_io;
        const service_module = @import("../peer/metadata_service.zig");
        const timeout = (Io.Timeout{ .duration = .{
            .clock = .awake,
            .raw = .fromMilliseconds(5000),
        } }).toDeadline(io);
        const stream = try tcp_deadline.accept(io, self.server, timeout);
        defer stream.close(io);
        const channel: tcp.Channel = .{
            .network = .{ .io = io, .stream = stream, .timeout = timeout },
            .frame = self.frame,
            .layout = initial_layout,
        };
        var hash: [20]u8 = undefined;
        std.crypto.hash.Sha1.hash(self.info, &hash, .{});
        var reserved: [8]u8 = @splat(0);
        reserved[5] = 0x10;
        _ = try channel.exchange_handshake_features(.{
            .reserved = reserved,
            .info_hash = hash,
            .peer_id = @splat(9),
        });
        var nodes: [64]bencode.Node = undefined;
        var output: [service_module.output_bytes_max]u8 = undefined;
        var service = try service_module.Service.init(self.info, hash, &nodes);
        try channel.send(.{ .extended = .{ .id = 0, .payload = try service.handshake(&output) } });
        const blocks = metadata.block_count(@intCast(self.info.len));
        while (self.blocks_served < blocks) {
            const message = try channel.receive();
            if (message != .extended) continue;
            const response = try service.receive(message.extended, .{
                .nodes = &nodes,
                .output = &output,
            }) orelse continue;
            try channel.send(.{ .extended = response });
            self.blocks_served += 1;
        }
    }
};

fn large_info(allocator: std.mem.Allocator, length_bytes: usize) ![]u8 {
    const prefix = try std.fmt.allocPrint(allocator, "d1:x{d}:", .{length_bytes});
    defer allocator.free(prefix);
    const bytes = try allocator.alloc(u8, prefix.len + length_bytes + 1);
    @memcpy(bytes[0..prefix.len], prefix);
    for (bytes[prefix.len..][0..length_bytes], 0..) |*byte, index| byte.* = @truncate(index);
    bytes[bytes.len - 1] = 'e';
    return bytes;
}

test "metadata session: a startup memory region fetches an info dictionary above one MiB" {
    const io = testing_io;
    const allocator = std.testing.allocator;
    const info = try large_info(allocator, 3 * metadata.metadata_bytes_max / 2);
    defer allocator.free(info);
    try std.testing.expect(info.len > metadata.metadata_bytes_max);
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    const frame = try allocator.alloc(u8, wire.extension_bytes_max + 6);
    defer allocator.free(frame);
    var peer: LargeMetadataPeer = .{ .server = &server, .info = info, .frame = frame };
    var future = try io.concurrent(LargeMetadataPeer.serve, .{&peer});
    defer _ = future.cancel(io) catch {};
    const workspace = try allocator.create(Workspace);
    defer allocator.destroy(workspace);
    var memory = try metadata.Memory.init(allocator, .{ .bytes_max = 2 * 1024 * 1024 });
    defer memory.deinit(allocator);
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(info, &hash, .{});
    const options: Options = .{
        .address = .{ .ip4 = .loopback(server.socket.address.getPort()) },
        .info_hash = hash,
        .timeout_ms = 5000,
        .memory = memory,
    };
    const bytes = try fetch(io, options, workspace);
    try std.testing.expectEqualSlices(u8, info, bytes);
    try future.await(io);
    try std.testing.expectEqual(metadata.block_count(@intCast(info.len)), peer.blocks_served);
    var inline_options = options;
    inline_options.memory = null;
    peer.blocks_served = 0;
    var second = try io.concurrent(LargeMetadataPeer.serve, .{&peer});
    defer _ = second.cancel(io) catch {};
    try std.testing.expectError(error.MetadataTooLarge, fetch(io, inline_options, workspace));
}
