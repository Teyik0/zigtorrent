const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const operation_deadline = @import("../io/operation_deadline.zig");
const builtin = @import("builtin");
const download_machine = @import("../peer/download_machine.zig");
const stage_module = @import("../storage/piece_stage.zig");
const staged_download = @import("../session/staged_download.zig");
const transfer_deadline = @import("../session/transfer_deadline.zig");
const Io = std.Io;
const peer_failure = @import("peer_failure.zig");
const tcp_deadline = @import("tcp_deadline.zig");
const tcp_peer = @import("tcp_peer.zig");
const file_lock = @import("../storage/file_lock.zig");
const torrent_module = @import("../torrent/metainfo.zig");
const wire = @import("../peer/message.zig");
const state = @import("../peer/state.zig");
const piece_module = @import("../torrent/piece.zig");
const resume_module = @import("../storage/resume.zig");
const handshake = @import("../peer/handshake.zig");
const files_module = @import("../storage/files.zig");
const stream_module = @import("../session/stream.zig");
const seed = @import("../session/seed.zig");
const picker_module = @import("../torrent/picker.zig");
const request_window = @import("../peer/request_window.zig");
const piece_window = @import("../peer/piece_window.zig");
const progress_module = @import("../session/progress.zig");
const utp_stream = @import("utp/stream.zig");
const ip_filter_module = @import("ip_filter_controller.zig");
const mse_duplex = @import("mse/duplex.zig");
const mse_policy = @import("mse/policy.zig");
const proxy = @import("proxy/root.zig");

pub const Transport = enum { tcp, utp };

pub const piece_bytes_max = 1024 * 1024;
pub const piece_length_bytes_max = stage_module.piece_bytes_max;
pub const pieces_max = 65536;

pub const Network = struct {
    io: Io,
    stream: Io.net.Stream,
    timeout: Io.Timeout,
    idle_timeout_ms: ?u32 = null,

    pub fn operation_timeout(self: Network) Io.Timeout {
        return bounded_timeout(self.io, self.timeout, self.idle_timeout_ms);
    }
};

pub fn bounded_timeout(io: Io, timeout: Io.Timeout, idle_timeout_ms: ?u32) Io.Timeout {
    const idle_ms = idle_timeout_ms orelse return timeout;
    const deadline = timeout.toTimestamp(io);
    const clock = if (deadline) |value| value.clock else Io.Clock.awake;
    return idle_deadline(deadline, idle_ms, .{ .clock = clock, .raw = clock.now(io) });
}

fn idle_deadline(deadline: ?Io.Clock.Timestamp, idle_ms: u32, now: Io.Clock.Timestamp) Io.Timeout {
    var result = now;
    result.raw.nanoseconds +|= @as(i96, idle_ms) * std.time.ns_per_ms;
    if (deadline) |value| {
        if (value.raw.nanoseconds < result.raw.nanoseconds) result = value;
    }
    return .{ .deadline = result };
}

pub const Channel = struct {
    reader: ?*Io.Reader = null,
    writer: ?*Io.Writer = null,
    network: ?Network = null,
    utp: ?*utp_stream.Stream = null,
    utp_timeout: ?Io.Timeout = null,
    utp_idle_timeout_ms: ?u32 = null,
    handshake_prefix: ?[handshake.prefix_bytes_len]u8 = null,
    frame: []u8,
    layout: wire.Layout,
    fast_enabled: bool = false,
    ip_filter_lease: ?ip_filter_module.TcpLease = null,
    encryption: ?*mse_duplex.Duplex = null,

    pub fn attach_ip_filter(
        self: *Channel,
        controller: *ip_filter_module.Controller,
        peer_address: Io.net.IpAddress,
    ) !void {
        if (self.ip_filter_lease != null) return error.DuplicateIpFilterConnection;
        if (self.utp != null) return error.InvalidTransportState;
        const network = self.network orelse return error.NoTransport;
        self.ip_filter_lease = try controller.register_tcp(network.io, .{
            .stream = network.stream,
            .peer_address = peer_address,
        });
    }

    pub fn release_ip_filter(self: Channel) void {
        if (self.ip_filter_lease) |lease| lease.release();
    }

    fn check_ip_filter(self: Channel) !void {
        if (self.ip_filter_lease) |lease| try lease.check();
    }

    fn filter_transport_error(self: Channel, failure: anyerror) anyerror {
        if (failure == error.Canceled) return failure;
        self.check_ip_filter() catch |err| return err;
        return failure;
    }

    pub fn send(self: Channel, message: wire.Message) !void {
        try self.write_all(try wire.encode(message, self.layout, self.frame));
    }

    pub fn send_requests(self: Channel, requests: []const wire.Request) !void {
        return self.send_batch(.request, requests);
    }

    pub fn send_cancels(self: Channel, requests: []const wire.Request) !void {
        return self.send_batch(.cancel, requests);
    }

    const Batch = enum { request, cancel };

    fn send_batch(self: Channel, batch: Batch, requests: []const wire.Request) !void {
        if (requests.len > request_window.requests_per_send_max) return error.RequestsFull;
        var length: usize = 0;
        for (requests) |request| {
            const message: wire.Message = switch (batch) {
                .request => .{ .request = request },
                .cancel => .{ .cancel = request },
            };
            const encoded = try wire.encode(message, self.layout, self.frame[length..]);
            length += encoded.len;
        }
        if (length != 0) try self.write_all(self.frame[0..length]);
    }

    pub fn write_all(self: Channel, bytes: []const u8) !void {
        const duplex = self.encryption orelse return self.write_all_raw(bytes);
        try duplex.require_usable();
        if (duplex.mode != .rc4) return self.write_sealed(duplex, bytes);
        if (self.frame_owned(bytes)) |owned| {
            duplex.send(owned);
            return self.write_sealed(duplex, owned);
        }
        var chunk: [mse_duplex.chunk_bytes_max]u8 = undefined;
        var offset: usize = 0;
        while (offset < bytes.len) {
            const count = @min(chunk.len, bytes.len - offset);
            @memcpy(chunk[0..count], bytes[offset..][0..count]);
            duplex.send(chunk[0..count]);
            try self.write_sealed(duplex, chunk[0..count]);
            offset += count;
        }
    }

    fn write_sealed(self: Channel, duplex: *mse_duplex.Duplex, bytes: []const u8) !void {
        self.write_all_raw(bytes) catch |err| {
            duplex.failed = true;
            return err;
        };
    }

    fn frame_owned(self: Channel, bytes: []const u8) ?[]u8 {
        const start = @intFromPtr(bytes.ptr);
        const frame_start = @intFromPtr(self.frame.ptr);
        if (start < frame_start) return null;
        const offset = start - frame_start;
        if (offset > self.frame.len or bytes.len > self.frame.len - offset) return null;
        return self.frame[offset..][0..bytes.len];
    }

    fn write_all_raw(self: Channel, bytes: []const u8) !void {
        try self.check_ip_filter();
        if (self.utp) |transport|
            return transport.write_all_until(bytes, try self.utp_finish(.none, true));
        if (self.network) |network| {
            var offset: usize = 0;
            errdefer if (offset != 0 and offset < bytes.len)
                operation_deadline.end_writes(network.io, network.stream.socket.handle);
            while (offset < bytes.len) {
                try self.check_ip_filter();
                const timeout = try selected_timeout(network, .none);
                try require_time(network.io, timeout);
                const result = try network.io.operateTimeout(.{ .net_write = .{
                    .socket_handle = network.stream.socket.handle,
                    .data = &.{bytes[offset..]},
                } }, timeout);
                const count = result.net_write catch |err| return self.filter_transport_error(err);
                try self.check_ip_filter();
                if (count == 0) return error.EndOfStream;
                offset += count;
            }
        } else {
            const writer = self.writer orelse return error.NoTransport;
            try writer.writeAll(bytes);
            try writer.flush();
        }
    }

    pub fn read_all(self: Channel, bytes: []u8) !void {
        try self.check_ip_filter();
        if (self.utp) |transport| if (self.encryption == null)
            return transport.read_all_until(bytes, try self.utp_finish(.none, true));
        var offset: usize = 0;
        while (offset < bytes.len) {
            const count = self.read_some(bytes[offset..], .none) catch |err|
                return peer_failure.read_error(err, offset != 0);
            if (count == 0) return if (offset == 0) error.EndOfStream else error.TruncatedFrame;
            offset += count;
        }
    }

    pub fn read_some(self: Channel, bytes: []u8, timeout: Io.Timeout) !usize {
        if (bytes.len == 0) return 0;
        const duplex = self.encryption orelse return self.read_some_raw(bytes, timeout);
        try duplex.require_usable();
        if (duplex.pending_bytes().len != 0) return duplex.take_pending(bytes);
        const count = try self.read_some_raw(bytes, timeout);
        duplex.receive(bytes[0..count]);
        return count;
    }

    fn read_some_raw(self: Channel, bytes: []u8, timeout: Io.Timeout) !usize {
        try self.check_ip_filter();
        if (self.utp) |transport|
            return transport.read_some(bytes, try self.utp_finish(timeout, true));
        if (self.network) |network| {
            var slices = [_][]u8{bytes};
            const operation = try selected_timeout(network, timeout);
            try require_time(network.io, operation);
            const result = try network.io.operateTimeout(.{ .net_read = .{
                .socket_handle = network.stream.socket.handle,
                .data = &slices,
            } }, operation);
            const received = result.net_read catch |err| return self.filter_transport_error(err);
            try self.check_ip_filter();
            return received.data_len;
        }
        const reader = self.reader orelse return error.NoTransport;
        var slices = [_][]u8{bytes};
        return reader.readVec(&slices) catch |err| switch (err) {
            error.EndOfStream => 0,
            else => return err,
        };
    }

    pub fn set_timeout(self: *Channel, timeout: Io.Timeout) void {
        if (self.network) |*network| network.timeout = timeout;
        self.utp_timeout = timeout;
    }

    pub fn set_idle_timeout_ms(self: *Channel, timeout_ms: ?u32) void {
        if (self.network) |*network| network.idle_timeout_ms = timeout_ms;
        self.utp_idle_timeout_ms = timeout_ms;
    }

    pub fn finish(self: Channel, timeout: Io.Timeout) !void {
        const transport = self.utp orelse return;
        return transport.finish_until(try self.utp_finish(timeout, false));
    }

    pub fn finish_or_abort(self: Channel, timeout: Io.Timeout) !void {
        if (self.utp) |transport|
            return transport.finish_or_abort(try self.utp_finish(timeout, false));
        const network = self.network orelse return;
        const bounded = bounded_timeout(network.io, timeout, 25);
        try network.stream.shutdown(network.io, .send);
        var bytes: [1024]u8 = undefined;
        for (0..64) |_| {
            if (try self.read_some(&bytes, bounded) == 0) return;
        }
        return error.CloseDrainLimit;
    }

    fn utp_finish(self: Channel, timeout: Io.Timeout, configured: bool) !u64 {
        const transport = self.utp orelse return error.NoTransport;
        const selected = if (configured and timeout == .none)
            self.utp_timeout orelse timeout
        else
            timeout;
        var finish_us = try transport.timeout_deadline(selected);
        if (!configured) return finish_us;
        if (self.utp_timeout) |limit| {
            finish_us = try utp_stream.timeout_finish_us(transport.io, limit, finish_us);
        } else if (transport.operation_finish_us) |limit| finish_us = @min(finish_us, limit);
        if (self.utp_idle_timeout_ms) |idle| finish_us = try utp_stream.timeout_finish_us(
            transport.io,
            .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(idle) } },
            finish_us,
        );
        return finish_us;
    }

    pub fn receive_frame(self: Channel) ![]const u8 {
        if (self.frame.len < 4) return error.BufferTooSmall;
        try self.read_all(self.frame[0..4]);
        const length = std.mem.readInt(u32, self.frame[0..4], .big);
        if (length > self.frame.len - 4) return error.MessageTooLarge;
        self.read_all(self.frame[4..][0..length]) catch |err| {
            return peer_failure.read_error(err, true);
        };
        return self.frame[0 .. 4 + @as(usize, length)];
    }

    pub fn receive(self: Channel) !wire.Message {
        return (try wire.decode_with_options(try self.receive_frame(), self.layout, .{
            .fast_enabled = self.fast_enabled,
        })).message;
    }

    pub fn exchange_handshake(self: Channel, value: handshake.Handshake) !void {
        _ = try self.exchange_handshake_features(value);
    }

    pub fn exchange_handshake_features(
        self: Channel,
        value: handshake.Handshake,
    ) !handshake.Handshake {
        var bytes: [handshake.handshake_bytes_len]u8 = undefined;
        try self.write_all(try handshake.encode_handshake(value, &bytes));
        try self.read_handshake(&bytes);
        const decoded = try handshake.decode_handshake(&bytes, .{ .info_hash = value.info_hash });
        return decoded.handshake;
    }

    pub fn accept_handshake(
        self: Channel,
        value: handshake.Handshake,
        alternate_info_hash: ?[20]u8,
    ) !handshake.Handshake {
        var bytes: [handshake.handshake_bytes_len]u8 = undefined;
        try self.read_handshake(&bytes);
        const decoded = try handshake.decode_handshake_either(&bytes, .{
            .info_hash = value.info_hash,
        }, alternate_info_hash);
        var response = value;
        response.info_hash = decoded.handshake.info_hash;
        try self.write_all(try handshake.encode_handshake(response, &bytes));
        return decoded.handshake;
    }

    fn read_handshake(self: Channel, bytes: *[handshake.handshake_bytes_len]u8) !void {
        var offset: usize = 0;
        if (self.handshake_prefix) |prefix| {
            _ = try handshake.decode_prefix(&prefix);
            @memcpy(bytes[0..prefix.len], &prefix);
            offset = prefix.len;
        }
        self.read_all(bytes[offset..]) catch |err|
            return peer_failure.read_error(err, offset != 0);
    }
};

fn selected_timeout(network: Network, requested: Io.Timeout) !Io.Timeout {
    var result = try intersect_timeout(network.io, network.timeout, requested);
    if (network.idle_timeout_ms) |idle| result = try intersect_timeout(
        network.io,
        result,
        .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(idle) } },
    );
    return result;
}

fn require_time(io: Io, timeout: Io.Timeout) !void {
    if (timeout == .deadline and timeout.deadline.raw.nanoseconds <=
        Io.Clock.awake.now(io).nanoseconds) return error.Timeout;
}

fn intersect_timeout(io: Io, first: Io.Timeout, second: Io.Timeout) !Io.Timeout {
    const a = try utp_stream.timeout_finish_ns(io, first);
    const b = try utp_stream.timeout_finish_ns(io, second);
    const nanos = if (a) |value| if (b) |other| @min(value, other) else value else b orelse
        return .none;
    return .{ .deadline = .{ .clock = .awake, .raw = .fromNanoseconds(nanos) } };
}

pub fn layout_for(torrent: torrent_module.Torrent) !wire.Layout {
    if (torrent.piece_length_bytes > piece_length_bytes_max) return error.PieceTooLarge;
    if (torrent.piece_count() > pieces_max) return error.TooManyPieces;
    if (torrent.piece_length_bytes == 0) return error.InvalidPieceLength;
    const remainder = torrent.length_bytes % torrent.piece_length_bytes;
    const layout = wire.Layout{
        .piece_count = torrent.piece_count(),
        .piece_length_bytes = @intCast(torrent.piece_length_bytes),
        .last_piece_length_bytes = if (torrent.length_bytes == 0)
            0
        else
            @intCast(if (remainder == 0) torrent.piece_length_bytes else remainder),
    };
    try layout.validate();
    return layout;
}

pub const Fetch = struct {
    peer_filter: ?*ip_filter_module.Controller = null,
    address: Io.net.IpAddress,
    output_path: []const u8,
    timeout_ms: u32 = 30000,
    resume_existing: bool = false,
    progress: ?*progress_module.Progress = null,
    encryption: mse_policy.Settings = .{},
    proxy: ?proxy.Config = null,
};

pub const TransferOptions = struct {
    peer_filter: ?*ip_filter_module.Controller = null,
    address: Io.net.IpAddress,
    timeout_ms: u32 = 30000,
    peer_id: ?[20]u8 = null,
    deadline: ?Io.Clock.Timestamp = null,
    progress: ?*progress_module.Progress = null,
    live: ?*stream_module.Live = null,
    encryption: mse_policy.Settings = .{},
    proxy: ?proxy.Config = null,
};

pub const Workspace = struct {
    encryption: mse_duplex.Duplex = undefined,
    bytes: [piece_bytes_max]u8,
    stage: stage_module.Workspace,
    received: [piece_bytes_max / wire.block_bytes_max]bool,
    available: [pieces_max / 8]u8,
    verified: [pieces_max / 8]u8,
    pending: [request_window.requests_max]?state.Pending,
    frame: [wire.block_bytes_max + 13]u8,
    storage: files_module.Workspace,
};

pub fn fetch(
    io: Io,
    torrent: torrent_module.Torrent,
    options: Fetch,
    workspace: *Workspace,
) !void {
    _ = try layout_for(torrent);
    if (options.timeout_ms == 0) return error.InvalidTimeout;
    const storage = try files_module.open(io, torrent, .{
        .path = options.output_path,
        .resume_existing = options.resume_existing,
    }, &workspace.storage);
    defer storage.close(io);
    try fetch_with_storage(io, torrent, storage, .{
        .peer_filter = options.peer_filter,
        .address = options.address,
        .timeout_ms = options.timeout_ms,
        .progress = options.progress,
        .encryption = options.encryption,
        .proxy = options.proxy,
    }, workspace);
}

pub fn fetch_with_file(
    io: Io,
    torrent: torrent_module.Torrent,
    file: Io.File,
    options: TransferOptions,
    workspace: *Workspace,
) !void {
    return fetch_with_storage(io, torrent, .{ .single = file }, options, workspace);
}

pub fn fetch_with_storage(
    io: Io,
    torrent: torrent_module.Torrent,
    storage: files_module.Storage,
    options: TransferOptions,
    workspace: *Workspace,
) !void {
    const layout = try layout_for(torrent);
    if (options.timeout_ms == 0) return error.InvalidTimeout;
    const timeout: Io.Timeout = if (options.deadline) |timestamp|
        .{ .deadline = timestamp }
    else
        (Io.Timeout{ .duration = .{
            .clock = .awake,
            .raw = .fromMilliseconds(options.timeout_ms),
        } }).toDeadline(io);
    var peer = try state.Peer.init(layout, &workspace.available, &workspace.pending);
    if (options.progress) |progress| {
        progress.metadata(torrent.length_bytes, torrent.piece_count());
        progress.verifying();
    }
    const scan_finish = (timeout.toTimestamp(io) orelse return error.InvalidTimeout).raw;
    const count = try resume_module.scan_storage(io, storage, torrent, .{
        .piece = &workspace.bytes,
        .verified = &workspace.verified,
        .deadline_ms = scan_finish.toMilliseconds(),
    });
    if (options.live) |live| {
        try live.publish_verified(workspace.verified[0..layout.bitfield_bytes_len()]);
    }
    if (options.progress) |progress| progress.verified(torrent, &workspace.verified);
    if (count == torrent.piece_count()) return finish_storage(io, storage, options.progress);
    var connection = try tcp_peer.Connection.open(io, .{
        .address = options.address,
        .timeout = timeout,
        .peer_filter = options.peer_filter,
        .encryption = tcp_peer.encryption_for(
            options.encryption,
            torrent.info_hash,
            &workspace.encryption,
            null,
        ),
        .proxy = options.proxy,
    });
    defer connection.close(io);
    const channel = Channel{
        .network = .{ .io = io, .stream = connection.stream, .timeout = timeout },
        .ip_filter_lease = connection.filter_lease,
        .frame = &workspace.frame,
        .layout = layout,
        .encryption = connection.channel_encryption(),
    };
    try fetch_prepared(io, torrent, storage, .{
        .channel = channel,
        .peer = &peer,
        .workspace = workspace,
        .progress = options.progress,
        .live = options.live,
    }, .{ .peer_id = options.peer_id, .verified_count = count });
    try finish_storage(io, storage, options.progress);
}

pub const PieceTransfer = struct {
    channel: Channel,
    peer: *state.Peer,
    workspace: *Workspace,
    progress: ?*progress_module.Progress = null,
    live: ?*stream_module.Live = null,
};

pub const PreparedOptions = struct { peer_id: ?[20]u8 = null, verified_count: u32 };

pub fn fetch_prepared(
    io: Io,
    torrent: torrent_module.Torrent,
    storage: files_module.Storage,
    transfer: PieceTransfer,
    options: PreparedOptions,
) !void {
    const peer_id = options.peer_id orelse try seed.local_peer_id(io);
    try transfer.channel.exchange_handshake(.{
        .info_hash = torrent.info_hash,
        .peer_id = peer_id,
    });
    if (options.verified_count != 0) {
        const length = transfer.channel.layout.bitfield_bytes_len();
        try transfer.channel.send(.{ .bitfield = transfer.workspace.verified[0..length] });
    }
    try transfer.channel.send(.interested);
    transfer.peer.local_interested = true;
    if (transfer.progress) |progress| progress.transferring();
    try transfer_pieces(io, torrent, storage, transfer);
}

fn transfer_pieces(
    io: Io,
    torrent: torrent_module.Torrent,
    storage: files_module.Storage,
    transfer: PieceTransfer,
) !void {
    const workspace = transfer.workspace;
    if (torrent.piece_length_bytes <= workspace.bytes.len / 2)
        return transfer_pipelined(io, torrent, storage, transfer);
    var stage: ?stage_module.Stage = if (torrent.piece_length_bytes > piece_bytes_max)
        try stage_module.Stage.open(io, &workspace.stage)
    else
        null;
    defer if (stage) |*active| active.close();
    const finish_ms = try channel_finish_ms(io, transfer.channel);
    var picker = try picker_module.Picker.init(torrent.piece_count());
    while (true) {
        const window = if (transfer.live) |live| live.window.load(.acquire) else 0;
        const index = (try picker.next(&workspace.verified, window)) orelse break;
        const info = try piece_module.info(torrent, index);
        const offset = @as(u64, index) * torrent.piece_length_bytes;
        if (stage) |*active| {
            const peer_timeout = if (transfer.channel.network) |network|
                network.idle_timeout_ms
            else
                null;
            try staged_download.download(transfer.channel, transfer.peer, active, info, .{
                .global_finish_ms = finish_ms,
                .peer_timeout_ms = peer_timeout,
                .now_ms = Io.Clock.awake.now(io).toMilliseconds(),
            });
            try active.commit(storage, offset, finish_ms);
        } else {
            var assembler = try piece_module.Assembler.init(
                info,
                &workspace.bytes,
                &workspace.received,
            );
            try download_piece(transfer.channel, transfer.peer, &assembler);
            try storage.write(io, assembler.verified_bytes() orelse
                return error.PieceNotVerified, offset);
        }
        const shift: u3 = @intCast(index % 8);
        workspace.verified[index / 8] |= @as(u8, 0x80) >> shift;
        if (transfer.live) |live| try live.mark_downloaded(io, index);
        if (transfer.progress) |progress| progress.written(info.length_bytes);
        try transfer.channel.send(.{ .have = index });
    }
}

fn transfer_pipelined(
    io: Io,
    torrent: torrent_module.Torrent,
    storage: files_module.Storage,
    transfer: PieceTransfer,
) !void {
    var window = try piece_window.Window.init(
        &transfer.workspace.bytes,
        &transfer.workspace.received,
    );
    var picker = try picker_module.Picker.init(torrent.piece_count());
    var selected: [pieces_max / 8]u8 = transfer.workspace.verified;
    while (try fill_piece_window(torrent, transfer, &window, &picker, &selected)) {
        var requests: [request_window.requests_max]wire.Request = undefined;
        const reserved = try window.reserve(transfer.peer, .{
            .now_ms = @intCast(@max(0, Io.Clock.awake.now(io).toMilliseconds())),
            .timeout_ms = 30000,
        }, &requests);
        try transfer.channel.send_requests(reserved);
        try window.receive(transfer.peer, try transfer.channel.receive());
        for (&window.pieces, 0..) |*entry, index| {
            const active = if (entry.*) |*value| value else continue;
            const bytes = active.verified_bytes() orelse continue;
            try commit_pipelined(io, torrent, storage, transfer, active.piece_info, bytes);
            try window.release(index);
        }
    }
}

fn fill_piece_window(
    torrent: torrent_module.Torrent,
    transfer: PieceTransfer,
    window: *piece_window.Window,
    picker: *picker_module.Picker,
    selected: []u8,
) !bool {
    var active = false;
    for (0..window.pieces.len) |slot| {
        if (window.pieces[slot] != null) {
            active = true;
            continue;
        }
        const priority = if (transfer.live) |live| live.window.load(.acquire) else 0;
        const index = (try picker.next(selected, priority)) orelse continue;
        _ = try window.add(try piece_module.info(torrent, index));
        const shift: u3 = @intCast(index % 8);
        selected[index / 8] |= @as(u8, 0x80) >> shift;
        active = true;
    }
    return active;
}

fn commit_pipelined(
    io: Io,
    torrent: torrent_module.Torrent,
    storage: files_module.Storage,
    transfer: PieceTransfer,
    info: piece_module.Info,
    bytes: []const u8,
) !void {
    try storage.write(io, bytes, @as(u64, info.index) * torrent.piece_length_bytes);
    const shift: u3 = @intCast(info.index % 8);
    transfer.workspace.verified[info.index / 8] |= @as(u8, 0x80) >> shift;
    if (transfer.live) |live| try live.mark_downloaded(io, info.index);
    if (transfer.progress) |progress| progress.written(info.length_bytes);
    try transfer.channel.send(.{ .have = info.index });
}

fn channel_finish_ms(io: Io, channel: Channel) !i64 {
    if (channel.network) |network| {
        if (network.timeout.toTimestamp(io)) |finish| return finish.raw.toMilliseconds();
    }
    if (channel.utp) |utp| {
        return @intCast((utp.finish_us orelse try utp.default_finish()) / 1000);
    }
    return transfer_deadline.finish_ms(.{
        .now_ms = Io.Clock.awake.now(io).toMilliseconds(),
        .timeout_ms = 30000,
    });
}

pub fn finish_file(io: Io, file: Io.File, progress: ?*progress_module.Progress) !void {
    return finish_storage(io, .{ .single = file }, progress);
}

pub fn finish_storage(
    io: Io,
    storage: files_module.Storage,
    progress: ?*progress_module.Progress,
) !void {
    if (progress) |value| value.flushing();
    try storage.sync(io);
    files_module.share_all(io, storage);
    if (progress) |value| value.completed();
}

pub fn open_output(io: Io, options: Fetch) !Io.File {
    return if (options.resume_existing)
        try file_lock.open(io, Io.Dir.cwd(), options.output_path, .{
            .mode = .read_write,
            .allow_directory = false,
        }, .exclusive)
    else
        try file_lock.create(io, Io.Dir.cwd(), options.output_path, .{
            .exclusive = true,
            .read = true,
        });
}

fn download_piece(channel: Channel, peer: *state.Peer, assembler: *piece_module.Assembler) !void {
    const machine = try download_machine.Machine.init_from_parts(peer, assembler);
    while (!machine.verified()) {
        if (!peer.remote_choking and peer.has_piece(assembler.piece_info.index)) {
            const io = if (channel.network) |network| network.io else if (channel.utp) |utp|
                utp.io
            else
                return error.NoTransport;
            const now_ms = @max(0, Io.Clock.awake.now(io).toMilliseconds());
            var requests: [request_window.requests_max]wire.Request = undefined;
            const reserved = try machine.reserve(.{
                .now_ms = @intCast(now_ms),
                .timeout_ms = 30000,
            }, &requests);
            try channel.send_requests(reserved);
        }
        _ = try machine.receive(try channel.receive());
    }
}

test "tcp: bounded channel decodes concatenated frames and early exhaustion" {
    var reader: Io.Reader = .fixed("\x00\x00\x00\x01\x01\x00\x00\x00\x00");
    var output: [32]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    var frame: [32]u8 = undefined;
    const channel = Channel{
        .reader = &reader,
        .writer = &writer,
        .frame = &frame,
        .layout = .{
            .piece_count = 1,
            .piece_length_bytes = 3,
            .last_piece_length_bytes = 3,
        },
    };
    try std.testing.expect((try channel.receive()) == .unchoke);
    try std.testing.expect((try channel.receive()) == .keepalive);
    try channel.send(.interested);
    try std.testing.expectEqualSlices(u8, "\x00\x00\x00\x01\x02", writer.buffered());
    reader = .fixed("\xff\xff\xff\xff");
    try std.testing.expectError(error.MessageTooLarge, channel.receive());
    reader = .fixed("\x00\x00\x00\x01");
    try std.testing.expectError(error.TruncatedFrame, channel.receive());
}

const SyncFailure = struct {
    progress: *progress_module.Progress,
    observed_flushing: bool = false,
    failure: Io.File.SyncError,
    successful_calls: u32 = 0,
    calls: u32 = 0,
    base_io: Io = undefined,

    fn sync(userdata: ?*anyopaque, file: Io.File) Io.File.SyncError!void {
        const self: *SyncFailure = @ptrCast(@alignCast(userdata orelse return error.Unexpected));
        self.observed_flushing = self.progress.snapshot().phase == .flushing;
        self.calls += 1;
        if (self.calls <= self.successful_calls) return file.sync(self.base_io);
        return self.failure;
    }
};

test "tcp: disk failure and cancellation never publish completed" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "flush", .{ .read = true });
    defer file.close(io);
    var progress = progress_module.Progress.init();
    progress.metadata(3, 1);
    progress.written(3);
    var vtable = io.vtable.*;
    vtable.fileSync = SyncFailure.sync;
    for ([_]Io.File.SyncError{ error.NoSpaceLeft, error.Canceled }) |failure| {
        var context = SyncFailure{ .progress = &progress, .failure = failure };
        const failing_io = Io{ .userdata = &context, .vtable = &vtable };
        try std.testing.expectError(failure, finish_file(failing_io, file, &progress));
        try std.testing.expect(context.observed_flushing);
        try std.testing.expectEqual(progress_module.Phase.flushing, progress.snapshot().phase);
    }
    try finish_file(io, file, &progress);
    try std.testing.expectEqual(progress_module.Phase.completed, progress.snapshot().phase);
}

test "tcp: a failed second file flush prevents multi-file completion" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const first = try temporary.dir.createFile(io, "first", .{ .read = true });
    defer first.close(io);
    const second = try temporary.dir.createFile(io, "second", .{ .read = true });
    defer second.close(io);
    var workspace: files_module.Workspace = .{};
    workspace.entries[0] = .{ .file = first, .offset_bytes = 0, .length_bytes = 1 };
    workspace.entries[1] = .{ .file = second, .offset_bytes = 1, .length_bytes = 1 };
    workspace.count = 2;
    workspace.total_bytes = 2;
    const storage = files_module.Storage{ .multi = &workspace };
    try storage.write(io, "ab", 0);
    var progress: progress_module.Progress = .{};
    progress.metadata(2, 1);
    progress.written(2);
    var vtable = io.vtable.*;
    vtable.fileSync = SyncFailure.sync;
    for ([_]Io.File.SyncError{ error.NoSpaceLeft, error.Canceled }) |failure| {
        var context = SyncFailure{
            .progress = &progress,
            .failure = failure,
            .base_io = io,
            .successful_calls = 1,
        };
        const failing_io = Io{ .userdata = &context, .vtable = &vtable };
        try std.testing.expectError(failure, finish_storage(failing_io, storage, &progress));
        try std.testing.expectEqual(@as(u32, 2), context.calls);
        try std.testing.expectEqual(progress_module.Phase.flushing, progress.snapshot().phase);
    }
    try finish_storage(io, storage, &progress);
    try std.testing.expectEqual(progress_module.Phase.completed, progress.snapshot().phase);
}

test "tcp: complete resume publishes verified bytes without counting them as written" {
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash("abc", &hash, .{});
    var metadata: [256]u8 = undefined;
    const source = try std.fmt.bufPrint(
        &metadata,
        "d4:infod6:lengthi3e4:name1:x12:piece lengthi3e6:pieces20:{s}ee",
        .{hash},
    );
    var nodes: [32]@import("../bencode.zig").Node = undefined;
    var files: [1]torrent_module.File = undefined;
    var paths: [1]@import("../bencode.zig").Span = undefined;
    const torrent = try torrent_module.parse(source, .{
        .nodes = &nodes,
        .files = &files,
        .path_components = &paths,
    });
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "complete", .{ .read = true });
    defer file.close(io);
    try file.writePositionalAll(io, "abc", 0);
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var progress = progress_module.Progress.init();
    try fetch_with_file(io, torrent, file, .{
        .address = .{ .ip4 = .loopback(0) },
        .progress = &progress,
    }, workspace);
    const snapshot = progress.snapshot();
    try std.testing.expectEqual(progress_module.Phase.completed, snapshot.phase);
    try std.testing.expectEqual(@as(u64, 3), snapshot.total_bytes);
    try std.testing.expectEqual(@as(u64, 3), snapshot.verified_bytes);
    try std.testing.expectEqual(@as(u64, 0), snapshot.written_bytes);
    try std.testing.expect(resume_module.has_piece(&workspace.verified, 0));
}

test "tcp: encrypted frames sealed in place match the chunked keystream" {
    const secret: [96]u8 = @splat(7);
    const info_hash: [20]u8 = @splat(3);
    var block: [wire.block_bytes_max]u8 = undefined;
    for (&block, 0..) |*byte, index| byte.* = @truncate(index *% 31);
    const message: wire.Message = .{ .piece = .{
        .piece_index = 0,
        .begin_bytes = 0,
        .block = &block,
    } };
    const layout: wire.Layout = .{
        .piece_count = 1,
        .piece_length_bytes = wire.block_bytes_max,
        .last_piece_length_bytes = wire.block_bytes_max,
    };
    var outputs: [3][wire.block_bytes_max + 13]u8 = undefined;
    var plain: [wire.block_bytes_max + 13]u8 = undefined;
    const encoded = try wire.encode(message, layout, &plain);
    for (&outputs, 0..) |*output, mode_index| {
        var duplex: mse_duplex.Duplex = .{
            .mode = if (mode_index == 2) .plaintext else .rc4,
            .info_hash = info_hash,
            .ciphers = .init(secret, info_hash, true),
        };
        var writer: Io.Writer = .fixed(output);
        var frame: [wire.block_bytes_max + 13]u8 = undefined;
        const channel: Channel = .{
            .writer = &writer,
            .frame = &frame,
            .layout = layout,
            .encryption = &duplex,
        };
        if (mode_index == 0) try channel.send(message) else try channel.write_all(encoded);
        try std.testing.expectEqual(encoded.len, writer.end);
        try std.testing.expect(!duplex.failed);
    }
    try std.testing.expectEqualSlices(u8, &outputs[1], &outputs[0]);
    try std.testing.expectEqualSlices(u8, encoded, &outputs[2]);
    try std.testing.expect(!std.mem.eql(u8, encoded, &outputs[0]));
    var decrypt = mse_duplex.Duplex{
        .mode = .rc4,
        .info_hash = info_hash,
        .ciphers = .init(secret, info_hash, false),
    };
    decrypt.receive(&outputs[0]);
    try std.testing.expectEqualSlices(u8, encoded, &outputs[0]);
}

test "tcp: bounded request batches encode exact frames before any write" {
    const layout = wire.Layout{
        .piece_count = 1,
        .piece_length_bytes = wire.block_bytes_max * request_window.requests_per_send_max,
        .last_piece_length_bytes = wire.block_bytes_max * request_window.requests_per_send_max,
    };
    var requests: [request_window.requests_per_send_max + 1]wire.Request = undefined;
    for (&requests, 0..) |*request, index| {
        request.* = .{
            .piece_index = 0,
            .begin_bytes = @intCast(index * wire.block_bytes_max),
            .length_bytes = wire.block_bytes_max,
        };
    }
    var frame: [17 * request_window.requests_per_send_max]u8 = undefined;
    var output: [17 * request_window.requests_per_send_max]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    var channel = Channel{ .writer = &writer, .frame = &frame, .layout = layout };
    try channel.send_requests(requests[0..request_window.requests_per_send_max]);
    try std.testing.expectEqual(frame.len, writer.buffered().len);
    for (requests[0..request_window.requests_per_send_max], 0..) |request, index| {
        const decoded = try wire.decode(writer.buffered()[index * 17 ..][0..17], layout);
        try std.testing.expectEqualDeep(request, decoded.message.request);
    }
    writer = .fixed(&output);
    try channel.send_cancels(requests[0..2]);
    for (requests[0..2], 0..) |request, index| {
        const decoded = try wire.decode(writer.buffered()[index * 17 ..][0..17], layout);
        try std.testing.expectEqualDeep(request, decoded.message.cancel);
    }
    writer = .fixed(&output);
    try std.testing.expectError(error.RequestsFull, channel.send_requests(&requests));
    try std.testing.expectEqual(@as(usize, 0), writer.buffered().len);
    channel.frame = frame[0 .. frame.len - 1];
    try std.testing.expectError(
        error.BufferTooSmall,
        channel.send_requests(requests[0..request_window.requests_per_send_max]),
    );
    try std.testing.expectEqual(@as(usize, 0), writer.buffered().len);
}

test "TCP: idle operations refresh without extending the global deadline" {
    const now: Io.Clock.Timestamp = .{
        .clock = .awake,
        .raw = .{ .nanoseconds = 900000000 },
    };
    const finish: Io.Clock.Timestamp = .{
        .clock = .awake,
        .raw = .{ .nanoseconds = 1000000000 },
    };
    try std.testing.expectEqual(
        @as(i96, 920000000),
        idle_deadline(finish, 20, now).deadline.raw.nanoseconds,
    );
    try std.testing.expectEqual(
        @as(i96, 1000000000),
        idle_deadline(finish, 200, now).deadline.raw.nanoseconds,
    );
    const expired: Io.Clock.Timestamp = .{
        .clock = .awake,
        .raw = .{ .nanoseconds = 850000000 },
    };
    try std.testing.expectEqual(
        @as(i96, 850000000),
        idle_deadline(expired, 20, now).deadline.raw.nanoseconds,
    );
    try std.testing.expectEqual(
        @as(i96, 920000000),
        idle_deadline(null, 20, now).deadline.raw.nanoseconds,
    );
}

test "tcp routed handshake: prefetched prefix preserves identity and following frame" {
    for ([_]bool{ false, true }) |accept| {
        const primary: [20]u8 = @splat(1);
        const remote_hash: [20]u8 = if (accept) @splat(2) else primary;
        var bytes: [handshake.handshake_bytes_len + 4]u8 = @splat(0);
        _ = try handshake.encode_handshake(.{
            .reserved = .{ 0, 0, 0, 0, 0, 0x10, 0, 0 },
            .info_hash = remote_hash,
            .peer_id = @splat(3),
        }, &bytes);
        var reader: Io.Reader = .fixed(bytes[handshake.prefix_bytes_len..]);
        var output: [128]u8 = undefined;
        var writer: Io.Writer = .fixed(&output);
        var frame: [32]u8 = undefined;
        const channel: Channel = .{
            .reader = &reader,
            .writer = &writer,
            .handshake_prefix = bytes[0..handshake.prefix_bytes_len].*,
            .frame = &frame,
            .layout = .{
                .piece_count = 0,
                .piece_length_bytes = 16384,
                .last_piece_length_bytes = 0,
            },
        };
        const hello: handshake.Handshake = .{ .info_hash = primary, .peer_id = @splat(4) };
        const remote = if (accept)
            try channel.accept_handshake(hello, remote_hash)
        else
            try channel.exchange_handshake_features(hello);
        try std.testing.expectEqualDeep(@as([20]u8, @splat(3)), remote.peer_id);
        try std.testing.expect(handshake.supports_extensions(remote.reserved));
        const response = try handshake.decode_handshake(writer.buffered(), .{
            .info_hash = remote_hash,
        });
        try std.testing.expectEqualDeep(hello.peer_id, response.handshake.peer_id);
        try std.testing.expect((try channel.receive()) == .keepalive);
    }
}

test "tcp routed handshake: missing peer id stays truncated and malformed prefix is rejected" {
    var bytes: [handshake.handshake_bytes_len]u8 = undefined;
    const hello: handshake.Handshake = .{ .info_hash = @splat(1), .peer_id = @splat(2) };
    _ = try handshake.encode_handshake(hello, &bytes);
    var frame: [32]u8 = undefined;
    var output: [128]u8 = undefined;
    for (0..20) |length| {
        var reader: Io.Reader = .fixed(bytes[48..][0..length]);
        var writer: Io.Writer = .fixed(&output);
        const channel: Channel = .{
            .reader = &reader,
            .writer = &writer,
            .handshake_prefix = bytes[0..48].*,
            .frame = &frame,
            .layout = .{
                .piece_count = 0,
                .piece_length_bytes = 16384,
                .last_piece_length_bytes = 0,
            },
        };
        try std.testing.expectError(error.TruncatedFrame, channel.accept_handshake(hello, null));
        try std.testing.expectEqual(@as(usize, 0), writer.buffered().len);
    }
    var reader: Io.Reader = .fixed(bytes[48..]);
    var writer: Io.Writer = .fixed(&output);
    bytes[0] = 0;
    const channel: Channel = .{
        .reader = &reader,
        .writer = &writer,
        .handshake_prefix = bytes[0..48].*,
        .frame = &frame,
        .layout = .{ .piece_count = 0, .piece_length_bytes = 16384, .last_piece_length_bytes = 0 },
    };
    try std.testing.expectError(error.InvalidProtocol, channel.accept_handshake(hello, null));
    try std.testing.expectEqual(@as(usize, 0), writer.buffered().len);
    bytes[0] = 19;
    bytes[28] ^= 0xff;
    var mismatched = channel;
    mismatched.handshake_prefix = bytes[0..48].*;
    try std.testing.expectError(error.InfoHashMismatch, mismatched.accept_handshake(hello, null));
    try std.testing.expectEqual(@as(usize, 0), writer.buffered().len);
}

test "tcp: accepting explicit alternate hash echoes matching swarm and rejects before writing" {
    const primary: [20]u8 = @splat(1);
    const alternate: [20]u8 = @splat(2);
    var bytes: [handshake.handshake_bytes_len + 4]u8 = @splat(0);
    _ = try handshake.encode_handshake(.{
        .reserved = .{ 0, 0, 0, 0, 0, 0x10, 0, 0x10 },
        .info_hash = alternate,
        .peer_id = @splat(3),
    }, &bytes);
    var reader: Io.Reader = .fixed(&bytes);
    var output: [128]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    var frame: [32]u8 = undefined;
    const channel: Channel = .{
        .reader = &reader,
        .writer = &writer,
        .frame = &frame,
        .layout = .{ .piece_count = 0, .piece_length_bytes = 16384, .last_piece_length_bytes = 0 },
    };
    const hello: handshake.Handshake = .{ .info_hash = primary, .peer_id = @splat(4) };
    const accepted = try channel.accept_handshake(hello, alternate);
    try std.testing.expectEqualSlices(u8, &alternate, &accepted.info_hash);
    const response = try handshake.decode_handshake(writer.buffered(), .{ .info_hash = alternate });
    try std.testing.expectEqualSlices(u8, &hello.peer_id, &response.handshake.peer_id);
    try std.testing.expectEqual(@as(u8, 0), response.handshake.reserved[7]);
    try std.testing.expect((try channel.receive()) == .keepalive);
    writer = .fixed(&output);
    reader = .fixed(&bytes);
    try std.testing.expectError(error.InfoHashMismatch, channel.accept_handshake(hello, null));
    try std.testing.expectEqual(@as(usize, 0), writer.buffered().len);
    reader = .fixed(bytes[0..20]);
    try std.testing.expectError(error.TruncatedFrame, channel.accept_handshake(hello, alternate));
    try std.testing.expectEqual(@as(usize, 0), writer.buffered().len);
}

const LargePeer = struct {
    io: Io,
    server: *Io.net.Server,
    file: Io.File,
    layout: wire.Layout,
    info_hash: [20]u8,
    responses: u32 = 0,

    fn run(self: *LargePeer) !void {
        const finish: Io.Timeout = .{ .duration = .{
            .clock = .awake,
            .raw = .fromSeconds(10),
        } };
        const stream = try tcp_deadline.accept(self.io, self.server, finish);
        defer stream.close(self.io);
        var frame: [wire.block_bytes_max + 13]u8 = undefined;
        var block: [wire.block_bytes_max]u8 = undefined;
        const channel: Channel = .{
            .network = .{ .io = self.io, .stream = stream, .timeout = finish.toDeadline(self.io) },
            .frame = &frame,
            .layout = self.layout,
        };
        _ = try channel.accept_handshake(.{
            .info_hash = self.info_hash,
            .peer_id = @splat(0x62),
        }, null);
        try channel.send(.{ .bitfield = "\xc0" });
        try channel.send(.unchoke);
        for (0..1024) |_| {
            const message = channel.receive() catch |err| {
                if (err == error.EndOfStream) return;
                return err;
            };
            if (message != .request) continue;
            const request = message.request;
            const offset = @as(u64, request.piece_index) * self.layout.piece_length_bytes +
                request.begin_bytes;
            const bytes = block[0..request.length_bytes];
            if (try self.file.readPositionalAll(self.io, bytes, offset) != bytes.len)
                return error.FileLengthMismatch;
            try channel.send(.{ .piece = .{
                .piece_index = request.piece_index,
                .begin_bytes = request.begin_bytes,
                .block = bytes,
            } });
            self.responses += 1;
        }
        return error.TooManyPackets;
    }
};

fn write_test_piece(io: Io, file: Io.File, offset: u64, length: u32, byte: u8) ![20]u8 {
    const bytes: [wire.block_bytes_max]u8 = @splat(byte);
    var digest = std.crypto.hash.Sha1.init(.{});
    var cursor: u32 = 0;
    while (cursor < length) {
        const count = @min(bytes.len, length - cursor);
        try file.writePositionalAll(io, bytes[0..count], offset + cursor);
        digest.update(bytes[0..count]);
        cursor += @intCast(count);
    }
    var hash: [20]u8 = undefined;
    digest.final(&hash);
    return hash;
}

test "tcp: staged four MiB piece followed by short tail commits and resumes over a real peer" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const source = try temporary.dir.createFile(io, "source", .{ .read = true });
    defer source.close(io);
    const output = try temporary.dir.createFile(io, "output", .{ .read = true });
    defer output.close(io);
    const large = 4 * 1024 * 1024;
    const tail = 32769;
    var hashes: [40]u8 = undefined;
    hashes[0..20].* = try write_test_piece(io, source, 0, large, 0x52);
    hashes[20..40].* = try write_test_piece(io, source, large, tail, 0x53);
    const torrent: torrent_module.Torrent = .{
        .source = &hashes,
        .files = &.{},
        .path_components = &.{},
        .announce = .{},
        .info = .{},
        .name = .{},
        .pieces = .{ .start = 0, .end = hashes.len },
        .length_bytes = large + tail,
        .piece_length_bytes = large,
        .info_hash = @splat(0x61),
    };
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    var peer: LargePeer = .{
        .io = io,
        .server = &server,
        .file = source,
        .layout = try layout_for(torrent),
        .info_hash = torrent.info_hash,
    };
    var future = try io.concurrent(LargePeer.run, .{&peer});
    defer future.cancel(io) catch {};
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var progress: progress_module.Progress = .{};
    try fetch_with_file(io, torrent, output, .{
        .address = server.socket.address,
        .timeout_ms = 10000,
        .progress = &progress,
    }, workspace);
    try future.await(io);
    try std.testing.expectEqual(@as(u32, 259), peer.responses);
    try std.testing.expectEqual(@as(u64, large + tail), progress.snapshot().written_bytes);
    try verify_large_resume(io, output, torrent);
}

fn verify_large_resume(io: Io, output: Io.File, torrent: torrent_module.Torrent) !void {
    var scratch: [wire.block_bytes_max]u8 = undefined;
    var verified: [1]u8 = undefined;
    const buffers: resume_module.Buffers = .{ .piece = &scratch, .verified = &verified };
    try std.testing.expectEqual(@as(u32, 2), try resume_module.scan(io, output, torrent, buffers));
    try std.testing.expectEqual(@as(u8, 0xc0), verified[0]);
    try output.writePositionalAll(io, "X", 1);
    try std.testing.expectEqual(@as(u32, 1), try resume_module.scan(io, output, torrent, buffers));
    try std.testing.expectEqual(@as(u8, 0x40), verified[0]);
    try output.setLength(io, torrent.piece_length_bytes + 10);
    try std.testing.expectEqual(@as(u32, 0), try resume_module.scan(io, output, torrent, buffers));
    var expired = buffers;
    expired.deadline_ms = 0;
    try std.testing.expectError(error.Timeout, resume_module.scan(io, output, torrent, expired));
}

const FilterSocketPair = struct {
    client: Io.net.Stream,
    remote: Io.net.Stream,
    remote_address: Io.net.IpAddress,

    fn init(io: Io) !FilterSocketPair {
        var listener = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
        defer listener.deinit(io);
        const timeout = bounded_timeout(io, .none, 2000);
        const client = try tcp_deadline.connect(io, listener.socket.address, timeout);
        errdefer client.close(io);
        const remote = try tcp_deadline.accept(io, &listener, timeout);
        return .{ .client = client, .remote = remote, .remote_address = listener.socket.address };
    }

    fn close(self: FilterSocketPair, io: Io) void {
        self.client.close(io);
        self.remote.close(io);
    }

    fn channel(stream: Io.net.Stream, io: Io, frame: []u8) Channel {
        return .{
            .network = .{ .io = io, .stream = stream, .timeout = bounded_timeout(io, .none, 2000) },
            .frame = frame,
            .layout = .{ .piece_count = 0, .piece_length_bytes = 1, .last_piece_length_bytes = 0 },
        };
    }
};

test "tcp IP filter: a real denied peer gets EOF and copied channels retain lease ownership" {
    const io = testing_io;
    const controller = try std.testing.allocator.create(ip_filter_module.Controller);
    defer std.testing.allocator.destroy(controller);
    in_place.assign_defaults(@TypeOf(controller.*), controller);
    const pair = try FilterSocketPair.init(io);
    defer pair.close(io);
    var frame: [32]u8 = undefined;
    var channel = FilterSocketPair.channel(pair.client, io, &frame);
    try channel.attach_ip_filter(controller, pair.remote_address);
    defer channel.release_ip_filter();
    try std.testing.expectError(
        error.DuplicateIpFilterConnection,
        channel.attach_ip_filter(controller, pair.remote_address),
    );
    const copied = channel;
    var remote_frame: [32]u8 = undefined;
    const remote = FilterSocketPair.channel(pair.remote, io, &remote_frame);
    try channel.write_all("up");
    var bytes: [2]u8 = undefined;
    try remote.read_all(&bytes);
    try std.testing.expectEqualStrings("up", &bytes);
    try remote.write_all("ok");
    try channel.read_all(&bytes);
    try std.testing.expectEqualStrings("ok", &bytes);
    const denied = try controller.ban(io, pair.remote_address);
    try std.testing.expectEqual(@as(u64, 1), denied.tcp_shutdown_attempts);
    try std.testing.expectEqual(@as(u64, 0), denied.tcp_shutdown_failures);
    try std.testing.expectEqual(@as(u32, 0), denied.pending_tcp_shutdowns);
    try std.testing.expectError(error.IpAddressBlocked, channel.write_all("no"));
    try std.testing.expectError(error.IpAddressBlocked, copied.read_some(&bytes, .none));
    try std.testing.expectEqual(@as(usize, 0), try remote.read_some(&bytes, .none));
    _ = try controller.configure(io, &.{});
    try std.testing.expectError(error.IpAddressBlocked, copied.write_all("no"));
    channel.release_ip_filter();
    try std.testing.expectError(error.InvalidIpFilterLease, copied.read_some(&bytes, .none));
    try std.testing.expectEqual(@as(u32, 0), controller.snapshot(io).tcp_connections);
}

test "tcp IP filter: IPv4 ban terminates a mapped remote registration on a real socket" {
    const io = testing_io;
    const controller = try std.testing.allocator.create(ip_filter_module.Controller);
    defer std.testing.allocator.destroy(controller);
    in_place.assign_defaults(@TypeOf(controller.*), controller);
    const pair = try FilterSocketPair.init(io);
    defer pair.close(io);
    const mapped: Io.net.IpAddress = .{ .ip6 = .fromIp4(pair.remote_address.ip4) };
    var frame: [32]u8 = undefined;
    var channel = FilterSocketPair.channel(pair.client, io, &frame);
    try channel.attach_ip_filter(controller, mapped);
    defer channel.release_ip_filter();
    var remote_frame: [32]u8 = undefined;
    const remote = FilterSocketPair.channel(pair.remote, io, &remote_frame);
    try channel.write_all("up");
    var bytes: [2]u8 = undefined;
    try remote.read_all(&bytes);
    try std.testing.expectEqualStrings("up", &bytes);
    const denied = try controller.ban_peer(io, pair.remote_address);
    try std.testing.expectEqual(@as(u64, 1), denied.tcp_shutdown_attempts);
    try std.testing.expectEqual(@as(u64, 0), denied.tcp_shutdown_failures);
    try std.testing.expectError(error.IpAddressBlocked, channel.write_all("no"));
    try std.testing.expectEqual(@as(usize, 0), try remote.read_some(&bytes, .none));
}

const FilterConcurrentRead = struct {
    channel: Channel,
    started: std.atomic.Value(bool) = .init(false),

    fn run(self: *FilterConcurrentRead) !usize {
        self.started.store(true, .release);
        var bytes: [1]u8 = undefined;
        return self.channel.read_some(&bytes, .none);
    }
};

test "tcp IP filter: concurrent read and ban terminate before the original deadline" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    const io = testing_io;
    const controller = try std.testing.allocator.create(ip_filter_module.Controller);
    defer std.testing.allocator.destroy(controller);
    in_place.assign_defaults(@TypeOf(controller.*), controller);
    const pair = try FilterSocketPair.init(io);
    defer pair.close(io);
    var frame: [32]u8 = undefined;
    var channel = FilterSocketPair.channel(pair.client, io, &frame);
    try channel.attach_ip_filter(controller, pair.remote_address);
    defer channel.release_ip_filter();
    var reader: FilterConcurrentRead = .{ .channel = channel };
    var future = try io.concurrent(FilterConcurrentRead.run, .{&reader});
    defer _ = future.cancel(io) catch 0;
    const started_ms = Io.Clock.awake.now(io).toMilliseconds();
    while (!reader.started.load(.acquire)) {
        if (Io.Clock.awake.now(io).toMilliseconds() - started_ms > 1000)
            return error.TestReaderNotStarted;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    try io.sleep(.fromMilliseconds(10), .awake);
    _ = try controller.ban(io, pair.remote_address);
    try std.testing.expectError(error.IpAddressBlocked, future.await(io));
    try std.testing.expect(Io.Clock.awake.now(io).toMilliseconds() - started_ms < 1000);
}

test "tcp: shared channel partial reads preserve memory EOF and raw truncation" {
    var reader: Io.Reader = .fixed("abcde");
    var written: [8]u8 = undefined;
    var writer: Io.Writer = .fixed(&written);
    var frame: [32]u8 = undefined;
    var channel: Channel = .{
        .reader = &reader,
        .writer = &writer,
        .frame = &frame,
        .layout = .{ .piece_count = 0, .piece_length_bytes = 1, .last_piece_length_bytes = 0 },
    };
    channel.set_timeout(.none);
    channel.set_idle_timeout_ms(10);
    var output: [8]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 2), try channel.read_some(output[0..2], .none));
    try std.testing.expectEqualStrings("ab", output[0..2]);
    try std.testing.expectEqual(@as(usize, 3), try channel.read_some(&output, .none));
    try std.testing.expectEqualStrings("cde", output[0..3]);
    try std.testing.expectEqual(@as(usize, 0), try channel.read_some(&output, .none));
    reader = .fixed("xy");
    try std.testing.expectError(error.TruncatedFrame, channel.read_all(output[0..3]));
    try std.testing.expectEqualStrings("xy", output[0..2]);
    try channel.write_all("raw");
    try std.testing.expectEqualStrings("raw", writer.buffered());
    try channel.finish(.none);
}

test "tcp: bounded finish sends EOF and times out when remote keeps sending side open" {
    const io = testing_io;
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    const timeout = bounded_timeout(io, .none, 2000);
    const client = try tcp_deadline.connect(io, server.socket.address, timeout);
    defer client.close(io);
    const remote = try tcp_deadline.accept(io, &server, timeout);
    defer remote.close(io);
    var frame: [32]u8 = undefined;
    const channel: Channel = .{
        .network = .{ .io = io, .stream = client, .timeout = timeout },
        .frame = &frame,
        .layout = .{ .piece_count = 0, .piece_length_bytes = 1, .last_piece_length_bytes = 0 },
    };
    try std.testing.expectError(error.Timeout, channel.finish_or_abort(timeout));
    const remote_channel: Channel = .{
        .network = .{ .io = io, .stream = remote, .timeout = timeout },
        .frame = &frame,
        .layout = channel.layout,
    };
    var byte: [1]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 0), try remote_channel.read_some(&byte, timeout));
}

test "tcp: partial socket timeout is recoverable and channel deadlines remain restrictive" {
    const io = testing_io;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var listener = try address.listen(io, .{});
    defer listener.deinit(io);
    const timeout: Io.Timeout = .{ .duration = .{
        .clock = .awake,
        .raw = .fromSeconds(2),
    } };
    const client = try tcp_deadline.connect(io, listener.socket.address, timeout);
    defer client.close(io);
    const remote = try listener.accept(io);
    var remote_open = true;
    defer if (remote_open) remote.close(io);
    var frame: [32]u8 = undefined;
    var channel: Channel = .{
        .network = .{ .io = io, .stream = client, .timeout = timeout.toDeadline(io) },
        .frame = &frame,
        .layout = .{ .piece_count = 0, .piece_length_bytes = 1, .last_piece_length_bytes = 0 },
    };
    var output: [8]u8 = undefined;
    try std.testing.expectError(error.Timeout, channel.read_some(&output, .{
        .duration = .{ .clock = .awake, .raw = .fromMilliseconds(10) },
    }));
    const sender: Channel = .{
        .network = .{ .io = io, .stream = remote, .timeout = timeout.toDeadline(io) },
        .frame = &frame,
        .layout = channel.layout,
    };
    try sender.write_all("abc");
    const expired: Io.Timeout = .{ .deadline = .{
        .clock = .awake,
        .raw = .fromNanoseconds(Io.Clock.awake.now(io).nanoseconds - 1),
    } };
    channel.set_timeout(expired);
    try std.testing.expectError(error.Timeout, channel.read_some(&output, timeout));
    channel.set_timeout(timeout.toDeadline(io));
    channel.set_idle_timeout_ms(100);
    try std.testing.expectEqual(@as(usize, 3), try channel.read_some(&output, timeout));
    try std.testing.expectEqualStrings("abc", output[0..3]);
    remote.close(io);
    remote_open = false;
    try std.testing.expectEqual(@as(usize, 0), try channel.read_some(&output, timeout));
    try std.testing.expectError(error.EndOfStream, channel.read_all(output[0..1]));
}

fn write_frames(channel: Channel, frame: []const u8) !void {
    while (true) try channel.write_all(frame);
}

test "tcp: a frame cut by a cancellation is the last thing sent" {
    const io = testing_io;
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    const client = try server.socket.address.connect(io, .{ .mode = .stream, .protocol = .tcp });
    defer client.close(io);
    const accepted = try server.accept(io);
    defer accepted.close(io);
    const payload = try std.testing.allocator.alloc(u8, 1024 * 1024 + 1);
    defer std.testing.allocator.free(payload);
    @memset(payload, 0xaa);
    var frame: [64]u8 = undefined;
    const channel = Channel{
        .network = .{ .io = io, .stream = client, .timeout = .none, .idle_timeout_ms = 2000 },
        .frame = &frame,
        .layout = .{ .piece_count = 1, .piece_length_bytes = 1, .last_piece_length_bytes = 1 },
    };
    var writer = try io.concurrent(write_frames, .{ channel, payload });
    try io.sleep(.fromMilliseconds(300), .awake);
    try std.testing.expectError(error.Canceled, writer.cancel(io));
    if (channel.send(.{ .have = 0 })) |_| return error.TestUnexpectedResult else |_| {}
    client.shutdown(io, .send) catch {};
    const reading = Channel{
        .network = .{ .io = io, .stream = accepted, .timeout = .none, .idle_timeout_ms = 5000 },
        .frame = &frame,
        .layout = channel.layout,
    };
    while (true) {
        const count = try reading.read_some(payload, .none);
        if (count == 0) break;
        try std.testing.expect(std.mem.allEqual(u8, payload[0..count], 0xaa));
    }
}

test "tcp: persistent uTP channel defaults stay finite and explicit setters override them" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(utp_stream.Workspace);
    defer std.testing.allocator.destroy(workspace);
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const socket = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    var transport: utp_stream.Stream = .{
        .io = io,
        .socket = socket,
        .address = socket.address,
        .finish_us = null,
        .operation_timeout_ms = 20,
        .workspace = workspace,
        .connection = try @import("utp/connection.zig").Connection.start_client(
            &workspace.connection,
            .{ .seq_nr = 1, .now_us = 0 },
        ),
    };
    defer transport.deinit();
    var channel: Channel = .{ .utp = &transport, .frame = &.{}, .layout = undefined };
    const before_us = @divTrunc(Io.Clock.awake.now(io).nanoseconds, 1000);
    const default_us = try channel.utp_finish(.none, true);
    try std.testing.expect(default_us >= before_us + 20000 and default_us < before_us + 50000);
    channel.set_timeout(.{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(100) } });
    const configured_us = try channel.utp_finish(.none, true);
    try std.testing.expect(configured_us >= before_us + 100000);
    const explicit_us = try channel.utp_finish(.{
        .duration = .{ .clock = .awake, .raw = .fromMilliseconds(5) },
    }, true);
    try std.testing.expect(explicit_us < configured_us);
}
