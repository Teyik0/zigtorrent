const std = @import("std");
const bencode = @import("../bencode.zig");
const metainfo = @import("../torrent/metainfo.zig");
const piece = @import("../torrent/piece.zig");
const wire = @import("../peer/message.zig");
const state = @import("../peer/state.zig");
const handshake = @import("../peer/handshake.zig");
const framing = @import("../peer/framer.zig");
const metadata_service = @import("../peer/metadata_service.zig");

pub const source_bytes_max = 1024 * 1024;
pub const piece_bytes_max = 1024 * 1024;
pub const pieces_max = 65536;
pub const input_bytes_max = 65536;
pub const files_max = 64;
pub const paths_max = 4096;
pub const requests_max = 8;
pub const frames_max = 8388608;
const Nodes = [65536]bencode.Node;
const Runtime = struct {
    piece_bytes: [piece_bytes_max]u8,
    output: [framing.frame_bytes_max]u8,
    metadata_output: [metadata_service.output_bytes_max]u8,
    available: [pieces_max / 8]u8,
    handshake: [handshake.handshake_bytes_len]u8,
};
const scratch_bytes_max = @max(@sizeOf(Nodes), @sizeOf(Runtime));
const scratch_alignment = @max(@alignOf(Nodes), @alignOf(Runtime));
pub const Workspace = struct {
    source: [source_bytes_max]u8,
    files: [files_max]metainfo.File,
    paths: [paths_max]bencode.Span,
    frame: [framing.frame_bytes_max]u8,
    nodes: [512]bencode.Node,
    scratch: [scratch_bytes_max]u8 align(scratch_alignment),

    fn startup(self: *Workspace) *Nodes {
        return @ptrCast(&self.scratch);
    }

    fn runtime(self: *Workspace) *Runtime {
        return @ptrCast(&self.scratch);
    }
};

pub const Options = struct {
    peer_id: [20]u8,
    now_ms: u64,
    deadline_ms: u64,
    read_only: bool = false,
};
pub const Action = enum(u32) { need_input, read, output, ready, closed, fail };
pub const CloseReason = enum(u32) { none, peer_closed, canceled };
const Phase = enum { uninitialized, verifying, ready, handshake, serving, closed, failed };
const Borrow = enum { none, read, output };

pub const Session = struct {
    workspace: *Workspace = undefined,
    torrent: metainfo.Torrent = undefined,
    peer: state.Peer = undefined,
    service: metadata_service.Service = undefined,
    receiver: framing.Framer = undefined,
    peer_id: [20]u8 = undefined,
    phase: Phase = .uninitialized,
    borrowed: Borrow = .none,
    close_reason: CloseReason = .none,
    failure: ?anyerror = null,
    source_length: u32 = 0,
    total_bytes: u64 = 0,
    total_pieces: u32 = 0,
    verified_bytes: u64 = 0,
    uploaded_bytes: u64 = 0,
    consumed_bytes: u32 = 0,
    last_ms: u64 = 0,
    deadline_ms: u64 = 0,
    read_index: u32 = 0,
    read_length: u32 = 0,
    handshake_length: u32 = 0,
    output_length: u32 = 0,
    output_payload_bytes: u32 = 0,
    frames: u32 = 0,
    cache_index: ?u32 = null,
    requests: [requests_max]wire.Request = undefined,
    request_count: usize = 0,
    metadata_exchange: bool = false,
    remote_bitfield_seen: bool = false,
    peer_data_seen: bool = false,
    ending: bool = false,
    read_only: bool = false,
    empty_pending: [0]?state.Pending = .{},

    pub fn init(self: *Session, workspace: *Workspace, source: []const u8, options: Options) !void {
        if (self.borrowed != .none) return error.InputBusy;
        self.* = .{ .workspace = workspace };
        self.init_inner(source, options) catch |err| return self.poison(err);
    }

    fn init_inner(self: *Session, source: []const u8, options: Options) !void {
        if (options.deadline_ms <= options.now_ms or
            options.deadline_ms - options.now_ms > 60000) return error.InvalidTimeout;
        if (source.len > source_bytes_max) return error.InputTooLarge;
        if (source.ptr != self.workspace.source[0..].ptr) {
            if (overlap(source, &self.workspace.source)) return error.InvalidInputBuffer;
            @memcpy(self.workspace.source[0..source.len], source);
        }
        self.torrent = try metainfo.parse(self.workspace.source[0..source.len], .{
            .nodes = self.workspace.startup(),
            .files = &self.workspace.files,
            .path_components = &self.workspace.paths,
        });
        if (self.torrent.private_torrent) return error.PrivateTorrentUnsupported;
        const layout = try torrent_layout(self.torrent);
        self.service = try metadata_service.Service.init(
            try self.torrent.info_bytes(),
            self.torrent.info_hash,
            self.workspace.startup(),
        );
        self.peer = try state.Peer.init(
            layout,
            &self.workspace.runtime().available,
            &self.empty_pending,
        );
        self.receiver = try framing.Framer.init(&self.workspace.frame);
        self.source_length = @intCast(source.len);
        self.total_bytes = self.torrent.length_bytes;
        self.total_pieces = self.torrent.piece_count();
        self.peer_id = options.peer_id;
        self.last_ms = options.now_ms;
        self.deadline_ms = options.deadline_ms;
        self.read_only = options.read_only;
        if (self.read_only) {
            self.phase = .ready;
            return;
        }
        self.phase = .verifying;
        if (self.total_pieces == 0) self.phase = .ready else try self.schedule_read(0);
    }

    pub fn action(self: *const Session) Action {
        if (self.phase == .failed) return .fail;
        if (self.phase == .closed) return .closed;
        return switch (self.borrowed) {
            .read => .read,
            .output => .output,
            .none => if (self.phase == .ready) .ready else .need_input,
        };
    }

    pub fn read_destination(self: *Session) []u8 {
        if (self.borrowed != .read) return &.{};
        return self.workspace.runtime().piece_bytes[0..self.read_length];
    }

    pub fn read_offset(self: *const Session) u64 {
        return if (self.borrowed == .read)
            @as(u64, self.read_index) * self.torrent.piece_length_bytes
        else
            0;
    }

    pub fn output(self: *Session) []const u8 {
        if (self.borrowed != .output) return &.{};
        return self.workspace.runtime().output[0..self.output_length];
    }

    pub fn error_name(self: *const Session) []const u8 {
        return if (self.failure) |err| @errorName(err) else "";
    }

    pub fn begin_peer(self: *Session, now_ms: u64) !void {
        if (self.read_only) return error.InvalidEngineRequest;
        try self.tick(now_ms);
        if (self.phase != .ready or self.borrowed != .none) return error.InvalidEngineRequest;
        self.phase = .handshake;
        var reserved: [8]u8 = @splat(0);
        reserved[5] = 0x10;
        const bytes = try handshake.encode_handshake(.{
            .info_hash = self.torrent.info_hash,
            .peer_id = self.peer_id,
            .reserved = reserved,
        }, &self.workspace.runtime().output);
        self.set_output(bytes.len, 0);
    }

    pub fn begin_verified_read(self: *Session, index: u32, timing: struct {
        now_ms: u64,
        timeout_ms: u32,
    }) !void {
        if (!self.read_only or self.phase != .ready) return error.InvalidEngineRequest;
        if (self.borrowed != .none) return error.InputBusy;
        if (timing.timeout_ms == 0 or timing.timeout_ms > 60000) return error.InvalidTimeout;
        if (timing.now_ms < self.last_ms) return error.ClockWentBackwards;
        const deadline_ms = std.math.add(u64, timing.now_ms, timing.timeout_ms) catch
            return error.TimeOverflow;
        _ = try piece.info(self.torrent, index);
        self.deadline_ms = deadline_ms;
        self.last_ms = timing.now_ms;
        try self.schedule_read(index);
    }

    pub fn verified_read(self: *Session) []const u8 {
        if (!self.read_only or self.phase != .ready or self.borrowed != .none or
            self.cache_index == null) return &.{};
        return self.workspace.runtime().piece_bytes[0..self.read_length];
    }

    pub fn feed(self: *Session, bytes: []const u8, now_ms: u64) !void {
        self.consumed_bytes = 0;
        if (self.ending) return self.poison(error.InputEnded);
        if (self.borrowed != .none) return error.InputBusy;
        self.feed_inner(bytes, now_ms) catch |err| return self.poison(err);
    }

    fn feed_inner(self: *Session, bytes: []const u8, now_ms: u64) !void {
        try self.tick(now_ms);
        if (bytes.len > input_bytes_max) return error.InputTooLarge;
        if (overlap(bytes, &self.workspace.frame)) return error.InvalidInputBuffer;
        if (self.phase != .handshake and self.phase != .serving) return error.InvalidEngineRequest;
        if (self.phase == .handshake) {
            self.consumed_bytes = @intCast(try self.accept_handshake(bytes));
            if (self.borrowed != .none or self.phase == .handshake) return;
        }
        while (self.consumed_bytes < bytes.len and self.borrowed == .none and
            self.request_count < requests_max)
        {
            const result = try self.receiver.feed(bytes[self.consumed_bytes..]);
            self.consumed_bytes += @intCast(result.consumed_bytes);
            const frame = result.frame orelse break;
            if (self.frames == frames_max) return error.TooManyPackets;
            self.frames += 1;
            try self.receive((try wire.decode(frame, self.peer.layout)).message);
            self.receiver.release();
        }
        if (self.borrowed == .none) try self.advance();
    }

    fn accept_handshake(self: *Session, bytes: []const u8) !usize {
        const runtime = self.workspace.runtime();
        const length = @min(bytes.len, runtime.handshake.len - self.handshake_length);
        @memcpy(runtime.handshake[self.handshake_length..][0..length], bytes[0..length]);
        self.handshake_length += @intCast(length);
        if (self.handshake_length != runtime.handshake.len) return length;
        const decoded = try handshake.decode_handshake(
            &runtime.handshake,
            .{ .info_hash = self.torrent.info_hash },
        );
        self.peer.extensions_enabled = handshake.supports_extensions(decoded.handshake.reserved);
        self.phase = .serving;
        var output_length: usize = 0;
        if (self.peer.extensions_enabled) {
            const payload = try self.service.handshake(&runtime.metadata_output);
            const encoded = try wire.encode(
                .{ .extended = .{ .id = 0, .payload = payload } },
                self.peer.layout,
                &runtime.output,
            );
            output_length = encoded.len;
        }
        const bits = runtime.available[0..self.peer.layout.bitfield_bytes_len()];
        @memset(bits, 0xff);
        const remainder: u3 = @intCast(self.total_pieces % 8);
        if (remainder != 0) bits[bits.len - 1] = ~(@as(u8, 0xff) >> remainder);
        const bitfield = try wire.encode(
            .{ .bitfield = bits },
            self.peer.layout,
            runtime.output[output_length..],
        );
        @memset(bits, 0);
        self.set_output(output_length + bitfield.len, 0);
        return length;
    }

    fn receive(self: *Session, message: wire.Message) !void {
        if (message == .bitfield) {
            if (self.remote_bitfield_seen or self.peer_data_seen) return error.BitfieldOutOfOrder;
            self.remote_bitfield_seen = true;
            if (self.peer.received_message) {
                if (!self.metadata_exchange or !self.peer.extensions_enabled)
                    return error.BitfieldOutOfOrder;
                @memcpy(self.peer.available, message.bitfield);
                return;
            }
        }
        switch (message) {
            .have, .request, .piece, .cancel => self.peer_data_seen = true,
            else => {},
        }
        const event = try self.peer.receive(message);
        if (event == .extended) {
            const runtime = self.workspace.runtime();
            if (try self.service.receive(event.extended, .{
                .nodes = &self.workspace.nodes,
                .output = &runtime.metadata_output,
            })) |reply| {
                self.metadata_exchange = true;
                const bytes = try wire.encode(
                    .{ .extended = reply },
                    self.peer.layout,
                    &runtime.output,
                );
                self.set_output(bytes.len, 0);
            }
        } else if (event == .upload_request) {
            for (self.requests[0..self.request_count]) |queued| {
                if (request_equal(queued, event.upload_request)) return;
            }
            if (self.request_count == requests_max) return error.UploadQueueFull;
            self.requests[self.request_count] = event.upload_request;
            self.request_count += 1;
        } else if (event == .upload_cancel) self.remove_request(event.upload_cancel);
        if (self.peer.remote_interested and self.peer.local_choking and self.borrowed == .none) {
            const bytes = try wire.encode(
                .unchoke,
                self.peer.layout,
                &self.workspace.runtime().output,
            );
            self.peer.local_choking = false;
            self.set_output(bytes.len, 0);
        }
    }

    fn remove_request(self: *Session, request: wire.Request) void {
        var index: usize = 0;
        while (index < self.request_count) {
            if (request_equal(self.requests[index], request)) {
                self.request_count -= 1;
                std.mem.copyForwards(
                    wire.Request,
                    self.requests[index..self.request_count],
                    self.requests[index + 1 .. self.request_count + 1],
                );
            } else index += 1;
        }
    }

    fn advance(self: *Session) !void {
        if (self.phase != .serving or self.borrowed != .none or self.request_count == 0) return;
        const request = self.requests[0];
        if (self.cache_index != request.piece_index) return self.schedule_read(request.piece_index);
        const start = request.begin_bytes;
        const payload = self.workspace.runtime().piece_bytes[start..][0..request.length_bytes];
        const bytes = try wire.encode(.{ .piece = .{
            .piece_index = request.piece_index,
            .begin_bytes = request.begin_bytes,
            .block = payload,
        } }, self.peer.layout, &self.workspace.runtime().output);
        self.remove_request(request);
        self.set_output(bytes.len, request.length_bytes);
    }

    fn schedule_read(self: *Session, index: u32) !void {
        const info = try piece.info(self.torrent, index);
        self.cache_index = null;
        self.read_index = index;
        self.read_length = info.length_bytes;
        self.borrowed = .read;
    }

    fn set_output(self: *Session, length: usize, payload_bytes: u32) void {
        self.output_length = @intCast(length);
        self.output_payload_bytes = payload_bytes;
        self.borrowed = .output;
    }

    pub fn ack_read(self: *Session, success: bool, now_ms: u64) !void {
        self.ack_read_inner(success, now_ms) catch |err| return self.poison(err);
    }

    fn ack_read_inner(self: *Session, success: bool, now_ms: u64) !void {
        if (self.borrowed != .read) return error.InvalidEngineRequest;
        self.borrowed = .none;
        if (self.failure) |err| return err;
        if (self.phase == .closed or self.ending) return;
        try self.tick(now_ms);
        if (!success) return error.StorageReadFailed;
        const info = try piece.info(self.torrent, self.read_index);
        try piece.verify(info, self.workspace.runtime().piece_bytes[0..self.read_length]);
        self.cache_index = self.read_index;
        if (self.phase == .verifying) {
            self.verified_bytes += self.read_length;
            if (self.read_index + 1 == self.total_pieces) {
                self.phase = .ready;
                self.cache_index = null;
            } else try self.schedule_read(self.read_index + 1);
        } else try self.advance();
    }

    pub fn ack_output(self: *Session, success: bool, now_ms: u64) !void {
        self.ack_output_inner(success, now_ms) catch |err| return self.poison(err);
    }

    fn ack_output_inner(self: *Session, success: bool, now_ms: u64) !void {
        if (self.borrowed != .output) return error.InvalidEngineRequest;
        self.borrowed = .none;
        const payload_bytes = self.output_payload_bytes;
        self.output_payload_bytes = 0;
        self.output_length = 0;
        if (self.failure) |err| return err;
        if (self.phase == .closed or self.ending) return;
        try self.tick(now_ms);
        if (!success) return error.TransportWriteFailed;
        self.uploaded_bytes = std.math.add(u64, self.uploaded_bytes, payload_bytes) catch
            return error.CounterExhausted;
        try self.advance();
    }

    pub fn tick(self: *Session, now_ms: u64) !void {
        if (self.failure) |err| return err;
        if (self.phase == .closed) return;
        if (now_ms < self.last_ms) return self.poison(error.ClockWentBackwards);
        if (now_ms >= self.deadline_ms) return self.poison(error.Timeout);
        self.last_ms = now_ms;
    }

    pub fn end_feed(self: *Session, bytes: []const u8, now_ms: u64) !void {
        self.ending = true;
        self.consumed_bytes = 0;
        self.end_feed_inner(bytes, now_ms) catch |err| return self.poison(err);
    }

    fn end_feed_inner(self: *Session, bytes: []const u8, now_ms: u64) !void {
        try self.tick(now_ms);
        if (self.phase != .handshake and self.phase != .serving) return error.InvalidEngineRequest;
        if (bytes.len > input_bytes_max) return error.InputTooLarge;
        if (overlap(bytes, &self.workspace.frame)) return error.InvalidInputBuffer;
        if (self.handshake_length != handshake.handshake_bytes_len) {
            const runtime = self.workspace.runtime();
            const length = @min(bytes.len, runtime.handshake.len - self.handshake_length);
            @memcpy(runtime.handshake[self.handshake_length..][0..length], bytes[0..length]);
            self.handshake_length += @intCast(length);
            self.consumed_bytes = @intCast(length);
            if (self.handshake_length != handshake.handshake_bytes_len) return;
            _ = try handshake.decode_handshake(&runtime.handshake, .{
                .info_hash = self.torrent.info_hash,
            });
        }
        while (self.consumed_bytes < bytes.len) {
            const result = try self.receiver.feed(bytes[self.consumed_bytes..]);
            self.consumed_bytes += @intCast(result.consumed_bytes);
            const frame = result.frame orelse break;
            if (self.frames == frames_max) return error.TooManyPackets;
            self.frames += 1;
            _ = try wire.decode(frame, self.peer.layout);
            self.receiver.release();
        }
    }

    pub fn end_input(self: *Session, now_ms: u64) !void {
        self.ending = true;
        try self.tick(now_ms);
        if (self.phase != .handshake and self.phase != .serving) return error.InvalidEngineRequest;
        if (self.handshake_length != handshake.handshake_bytes_len or
            self.receiver.buffered_bytes != 0) return self.poison(error.TruncatedFrame);
        self.phase = .closed;
        self.close_reason = .peer_closed;
    }

    pub fn cancel(self: *Session) void {
        if (self.phase == .closed or self.phase == .failed) return;
        self.close_reason = .canceled;
        self.failure = error.Canceled;
        self.phase = .failed;
        self.cache_index = null;
    }

    pub fn poison(self: *Session, failure: anyerror) anyerror {
        if (self.failure == null) self.failure = failure;
        self.phase = .failed;
        self.cache_index = null;
        return self.failure.?;
    }
};

fn request_equal(first: wire.Request, second: wire.Request) bool {
    return first.piece_index == second.piece_index and first.begin_bytes == second.begin_bytes and
        first.length_bytes == second.length_bytes;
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

fn torrent_layout(torrent: metainfo.Torrent) !wire.Layout {
    if (torrent.piece_length_bytes > piece_bytes_max) return error.PieceTooLarge;
    const count = torrent.piece_count();
    if (count > pieces_max) return error.TooManyPieces;
    const last_length = if (count == 0) 0 else (try piece.info(torrent, count - 1)).length_bytes;
    const layout: wire.Layout = .{
        .piece_count = count,
        .piece_length_bytes = @intCast(torrent.piece_length_bytes),
        .last_piece_length_bytes = last_length,
    };
    try layout.validate();
    return layout;
}

const Fixture = struct {
    workspace: *Workspace,
    session: Session = .{},
    source: [512]u8 = undefined,
    source_length: usize = 0,
    data: [32771]u8 = undefined,

    fn init(self: *Fixture) !void {
        self.session = .{};
        self.workspace = try std.testing.allocator.create(Workspace);
        errdefer std.testing.allocator.destroy(self.workspace);
        for (&self.data, 0..) |*byte, index| byte.* = @intCast(index % 251);
        var writer: std.Io.Writer = .fixed(&self.source);
        try writer.writeAll("d4:infod6:lengthi32771e4:name1:a12:piece lengthi32768e6:pieces40:");
        for ([_][]const u8{ self.data[0..32768], self.data[32768..] }) |bytes| {
            var hash: [20]u8 = undefined;
            std.crypto.hash.Sha1.hash(bytes, &hash, .{});
            try writer.writeAll(&hash);
        }
        try writer.writeAll("ee");
        self.source_length = writer.end;
        try self.session.init(self.workspace, writer.buffered(), .{
            .peer_id = @splat(0x41),
            .now_ms = 100,
            .deadline_ms = 10000,
        });
    }

    fn deinit(self: *Fixture) void {
        std.testing.allocator.destroy(self.workspace);
    }

    fn acknowledge_read(self: *Fixture) !void {
        const destination = self.session.read_destination();
        const offset: usize = @intCast(self.session.read_offset());
        @memcpy(destination, self.data[offset..][0..destination.len]);
        try self.session.ack_read(true, 100);
    }

    fn ready(self: *Fixture) !void {
        while (self.session.action() == .read) try self.acknowledge_read();
        try std.testing.expectEqual(Action.ready, self.session.action());
    }

    fn connect_peer(self: *Fixture, extensions: bool) !void {
        try self.ready();
        try self.session.begin_peer(100);
        const local = try handshake.decode_handshake(
            self.session.output(),
            .{ .info_hash = self.session.torrent.info_hash },
        );
        try std.testing.expect(handshake.supports_extensions(local.handshake.reserved));
        try self.session.ack_output(true, 100);
        var hello: [68]u8 = undefined;
        var reserved: [8]u8 = @splat(0);
        if (extensions) reserved[5] = 0x10;
        _ = try handshake.encode_handshake(.{
            .info_hash = self.session.torrent.info_hash,
            .peer_id = @splat(0x42),
            .reserved = reserved,
        }, &hello);
        for (hello) |byte| try self.session.feed(&.{byte}, 100);
        try std.testing.expectEqual(Action.output, self.session.action());
        var outgoing = self.session.output();
        if (extensions) {
            const extended = try wire.decode(outgoing, self.session.peer.layout);
            try std.testing.expectEqual(@as(u8, 0), extended.message.extended.id);
            outgoing = outgoing[extended.consumed_bytes..];
        }
        const bitfield = (try wire.decode(outgoing, self.session.peer.layout)).message.bitfield;
        try std.testing.expectEqualSlices(u8, &.{0xc0}, bitfield);
        try self.session.ack_output(true, 100);
    }

    fn send(self: *Fixture, message: wire.Message) !void {
        var bytes: [256]u8 = undefined;
        const encoded = try wire.encode(message, self.session.peer.layout, &bytes);
        try self.session.feed(encoded, 100);
        try std.testing.expectEqual(encoded.len, self.session.consumed_bytes);
    }

    fn interested(self: *Fixture) !void {
        try self.send(.interested);
        try std.testing.expectEqual(wire.Message.unchoke, (try wire.decode(
            self.session.output(),
            self.session.peer.layout,
        )).message);
        try self.session.ack_output(true, 100);
    }
};

fn exchange_test_metadata(fixture: *Fixture) !void {
    try fixture.send(.{ .extended = .{ .id = 0, .payload = "d1:md11:ut_metadatai7eee" } });
    try fixture.send(.{ .extended = .{
        .id = 1,
        .payload = "d8:msg_typei0e5:piecei0ee",
    } });
    try fixture.session.ack_output(true, 100);
}

test "browser seed: BEP9 leecher may defer one bitfield until after interested" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try fixture.connect_peer(true);
    try exchange_test_metadata(&fixture);
    try fixture.interested();
    try fixture.send(.{ .bitfield = &.{0} });
    try fixture.send(.{ .request = .{
        .piece_index = 0,
        .begin_bytes = 0,
        .length_bytes = 3,
    } });
    try fixture.acknowledge_read();
    try fixture.session.ack_output(true, 100);
    try std.testing.expectEqual(@as(u64, 3), fixture.session.uploaded_bytes);
    try std.testing.expectError(error.BitfieldOutOfOrder, fixture.send(.{ .bitfield = &.{0} }));
}

test "browser seed: deferred bitfield still requires metadata exchange and precedes inventory" {
    var first: Fixture = undefined;
    try first.init();
    defer first.deinit();
    try first.connect_peer(true);
    try first.interested();
    try std.testing.expectError(error.BitfieldOutOfOrder, first.send(.{ .bitfield = &.{0} }));
    var second: Fixture = undefined;
    try second.init();
    defer second.deinit();
    try second.connect_peer(true);
    try exchange_test_metadata(&second);
    try second.interested();
    try second.send(.{ .have = 0 });
    try std.testing.expectError(error.BitfieldOutOfOrder, second.send(.{ .bitfield = &.{0} }));
}

test "browser seed: EOF drains partial framing without changing a pending read borrow" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try fixture.connect_peer(false);
    try fixture.interested();
    try fixture.send(.{ .request = .{
        .piece_index = 0,
        .begin_bytes = 0,
        .length_bytes = 3,
    } });
    const borrowed = fixture.session.read_destination();
    @memset(borrowed, 0x5a);
    try fixture.session.end_feed(&.{ 0, 0 }, 100);
    try std.testing.expect(std.mem.allEqual(u8, borrowed, 0x5a));
    try std.testing.expectEqual(@as(u32, 2), fixture.session.consumed_bytes);
    try std.testing.expectError(error.TruncatedFrame, fixture.session.end_input(100));
    try std.testing.expect(std.mem.allEqual(u8, borrowed, 0x5a));
    try std.testing.expectError(error.TruncatedFrame, fixture.session.ack_read(false, 100));
    try std.testing.expectEqual(@as(u64, 0), fixture.session.uploaded_bytes);
}

test "browser seed: complete queued frames may close without restarting a pending read" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try fixture.connect_peer(false);
    try fixture.interested();
    const request: wire.Request = .{ .piece_index = 0, .begin_bytes = 0, .length_bytes = 3 };
    try fixture.send(.{ .request = request });
    var frame: [32]u8 = undefined;
    const queued = try wire.encode(.{ .cancel = request }, fixture.session.peer.layout, &frame);
    try fixture.session.end_feed(queued, 100);
    try fixture.session.ack_read(true, 100);
    try std.testing.expectEqual(Action.need_input, fixture.session.action());
    try std.testing.expectEqual(@as(u64, 0), fixture.session.uploaded_bytes);
    try fixture.session.end_input(100);
    try std.testing.expectEqual(Action.closed, fixture.session.action());
    try std.testing.expectEqual(CloseReason.peer_closed, fixture.session.close_reason);
}

test "browser seed: startup verifies all pieces before ready and bitfield" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try std.testing.expectEqual(Action.read, fixture.session.action());
    try std.testing.expectEqual(@as(u64, 0), fixture.session.read_offset());
    try std.testing.expectEqual(@as(usize, 32768), fixture.session.read_destination().len);
    try fixture.acknowledge_read();
    try std.testing.expectEqual(@as(u64, 32768), fixture.session.verified_bytes);
    try std.testing.expectEqual(@as(u64, 32768), fixture.session.read_offset());
    try std.testing.expectEqual(@as(usize, 3), fixture.session.read_destination().len);
    try fixture.acknowledge_read();
    try std.testing.expectEqual(Action.ready, fixture.session.action());
    try std.testing.expectEqual(@as(u64, 32771), fixture.session.verified_bytes);
    try fixture.connect_peer(true);
    try std.testing.expectEqual(Action.need_input, fixture.session.action());
}

test "browser seed: startup corruption read failure clocks and cancel invalidate readiness" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    @memset(fixture.session.read_destination(), 0xff);
    try std.testing.expectError(error.HashMismatch, fixture.session.ack_read(true, 100));
    try std.testing.expectEqual(Action.fail, fixture.session.action());
    try std.testing.expectEqual(@as(u64, 0), fixture.session.verified_bytes);
    try fixture.session.init(fixture.workspace, fixture.source[0..fixture.source_length], .{
        .peer_id = @splat(0),
        .now_ms = 100,
        .deadline_ms = 1000,
    });
    const borrowed = fixture.session.read_destination();
    @memset(borrowed, 0x5a);
    fixture.session.cancel();
    try std.testing.expectEqual(Action.fail, fixture.session.action());
    try std.testing.expect(std.mem.allEqual(u8, borrowed, 0x5a));
    const owned_source = fixture.source[0..fixture.source_length];
    const workspace = fixture.workspace;
    try std.testing.expectError(error.InputBusy, fixture.session.init(workspace, owned_source, .{
        .peer_id = @splat(0),
        .now_ms = 100,
        .deadline_ms = 1000,
    }));
    try std.testing.expectError(error.Canceled, fixture.session.ack_read(true, 101));
    try std.testing.expectEqual(Borrow.none, fixture.session.borrowed);
}

test "browser seed: pipeline eight stops consumption and uploads only acknowledged payload" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try fixture.connect_peer(false);
    try fixture.interested();
    var requests: [9 * 17]u8 = undefined;
    for (0..9) |index| {
        _ = try wire.encode(.{ .request = .{
            .piece_index = 0,
            .begin_bytes = @intCast(index * 1024),
            .length_bytes = 1024,
        } }, fixture.session.peer.layout, requests[index * 17 ..][0..17]);
    }
    try fixture.session.feed(&requests, 100);
    try std.testing.expectEqual(@as(u32, 8 * 17), fixture.session.consumed_bytes);
    try std.testing.expectEqual(@as(usize, 8), fixture.session.request_count);
    try std.testing.expectEqual(Action.read, fixture.session.action());
    try std.testing.expectError(error.InputBusy, fixture.session.feed(requests[8 * 17 ..], 100));
    try fixture.acknowledge_read();
    for (0..8) |index| {
        const block = (try wire.decode(fixture.session.output(), fixture.session.peer.layout))
            .message.piece;
        try std.testing.expectEqualSlices(u8, fixture.data[index * 1024 ..][0..1024], block.block);
        try std.testing.expectEqual(@as(u64, index * 1024), fixture.session.uploaded_bytes);
        try fixture.session.ack_output(true, 100);
    }
    try std.testing.expectEqual(@as(u64, 8192), fixture.session.uploaded_bytes);
    try std.testing.expectEqual(Action.need_input, fixture.session.action());
    try fixture.session.feed(requests[8 * 17 ..], 100);
    try std.testing.expectEqual(Action.output, fixture.session.action());
    try fixture.session.ack_output(true, 100);
    try std.testing.expectEqual(@as(u64, 9216), fixture.session.uploaded_bytes);
    try fixture.session.end_input(100);
    try std.testing.expectEqual(Action.closed, fixture.session.action());
    try std.testing.expectEqual(CloseReason.peer_closed, fixture.session.close_reason);
    try std.testing.expectError(error.InvalidEngineRequest, fixture.session.begin_peer(100));
}

test "browser seed: BEP9 authentic metadata remapping and quotas use native service" {
    const metadata = @import("../peer/metadata.zig");
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try fixture.connect_peer(true);
    try fixture.send(.{ .extended = .{ .id = 0, .payload = "d1:md11:ut_metadatai9eee" } });
    const request: wire.Message = .{ .extended = .{
        .id = metadata_service.local_id,
        .payload = "d8:msg_typei0e5:piecei0ee",
    } };
    for (0..metadata_service.responses_factor + 1) |index| {
        try fixture.send(request);
        const response = (try wire.decode(fixture.session.output(), fixture.session.peer.layout))
            .message.extended;
        try std.testing.expectEqual(@as(u8, 9), response.id);
        const decoded = try metadata.decode(response.payload, &fixture.workspace.nodes);
        if (index < metadata_service.responses_factor) {
            try std.testing.expectEqualSlices(
                u8,
                try fixture.session.torrent.info_bytes(),
                decoded.data.block,
            );
        } else try std.testing.expectEqual(metadata.Message{ .reject = 0 }, decoded);
        try fixture.session.ack_output(true, 100);
    }
    try std.testing.expectEqual(@as(u64, 0), fixture.session.uploaded_bytes);
}

test "browser seed: cache eviction rereads whole pieces and corruption never emits data" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try fixture.connect_peer(false);
    try fixture.interested();
    try fixture.send(.{ .request = .{
        .piece_index = 1,
        .begin_bytes = 1,
        .length_bytes = 2,
    } });
    try std.testing.expectEqual(Action.read, fixture.session.action());
    try std.testing.expectEqual(@as(u64, 32768), fixture.session.read_offset());
    try std.testing.expectEqual(@as(usize, 3), fixture.session.read_destination().len);
    try fixture.acknowledge_read();
    const block = (try wire.decode(fixture.session.output(), fixture.session.peer.layout))
        .message.piece.block;
    try std.testing.expectEqualSlices(u8, fixture.data[32769..], block);
    try fixture.session.ack_output(true, 100);
    try std.testing.expectEqual(Action.need_input, fixture.session.action());
    try fixture.send(.{ .request = .{
        .piece_index = 0,
        .begin_bytes = 0,
        .length_bytes = 1,
    } });
    try std.testing.expectEqual(Action.read, fixture.session.action());
    @memcpy(fixture.session.read_destination(), fixture.data[0..32768]);
    fixture.session.read_destination()[100] ^= 1;
    try std.testing.expectError(error.HashMismatch, fixture.session.ack_read(true, 100));
    try std.testing.expectEqual(Action.fail, fixture.session.action());
    try std.testing.expectEqual(@as(usize, 0), fixture.session.output().len);
    try std.testing.expectEqual(@as(u64, 2), fixture.session.uploaded_bytes);
}

test "browser seed: cancel and duplicate requests remain bounded and last block does not close" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try fixture.connect_peer(false);
    try fixture.interested();
    const request: wire.Request = .{
        .piece_index = 1,
        .begin_bytes = 0,
        .length_bytes = 3,
    };
    var frames: [51]u8 = undefined;
    _ = try wire.encode(.{ .request = request }, fixture.session.peer.layout, frames[0..17]);
    _ = try wire.encode(.{ .request = request }, fixture.session.peer.layout, frames[17..34]);
    _ = try wire.encode(.{ .cancel = request }, fixture.session.peer.layout, frames[34..]);
    try fixture.session.feed(&frames, 100);
    try std.testing.expectEqual(@as(usize, 0), fixture.session.request_count);
    try std.testing.expectEqual(Action.need_input, fixture.session.action());
    try fixture.send(.{ .request = request });
    try fixture.acknowledge_read();
    try fixture.session.ack_output(true, 100);
    try std.testing.expectEqual(Action.need_input, fixture.session.action());
    try std.testing.expectEqual(@as(u64, 3), fixture.session.uploaded_bytes);
}

test "browser seed: EOF preserves outstanding read borrow until acknowledgement" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try fixture.connect_peer(false);
    try fixture.interested();
    try fixture.send(.{ .request = .{
        .piece_index = 0,
        .begin_bytes = 0,
        .length_bytes = 16,
    } });
    const borrowed = fixture.session.read_destination();
    @memset(borrowed, 0x33);
    try fixture.session.end_input(100);
    try std.testing.expectEqual(Action.closed, fixture.session.action());
    try std.testing.expect(std.mem.allEqual(u8, borrowed, 0x33));
    const owned_source = fixture.source[0..fixture.source_length];
    const workspace = fixture.workspace;
    try std.testing.expectError(error.InputBusy, fixture.session.init(workspace, owned_source, .{
        .peer_id = @splat(0),
        .now_ms = 100,
        .deadline_ms = 1000,
    }));
    try fixture.session.ack_read(false, 101);
    try std.testing.expectEqual(Action.closed, fixture.session.action());
    try std.testing.expectEqual(Borrow.none, fixture.session.borrowed);
    try std.testing.expectEqual(@as(u64, 0), fixture.session.uploaded_bytes);
}

test "browser seed: deadlines failed reads transport errors and malformed frames fail closed" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try std.testing.expectError(error.StorageReadFailed, fixture.session.ack_read(false, 100));
    try fixture.session.init(fixture.workspace, fixture.source[0..fixture.source_length], .{
        .peer_id = @splat(0),
        .now_ms = 100,
        .deadline_ms = 1000,
    });
    const borrowed = fixture.session.read_destination();
    @memset(borrowed, 0x44);
    try std.testing.expectError(error.ClockWentBackwards, fixture.session.tick(99));
    try std.testing.expect(std.mem.allEqual(u8, borrowed, 0x44));
    try std.testing.expectError(error.ClockWentBackwards, fixture.session.ack_read(true, 101));
    try fixture.session.init(fixture.workspace, fixture.source[0..fixture.source_length], .{
        .peer_id = @splat(0),
        .now_ms = 100,
        .deadline_ms = 1000,
    });
    try fixture.connect_peer(false);
    try std.testing.expectError(
        error.MessageTooLarge,
        fixture.session.feed("\x7f\xff\xff\xff", 100),
    );
}

test "browser seed: empty public metadata is ready and private or hybrid inputs never read" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var session: Session = .{};
    const options: Options = .{
        .peer_id = @splat(0),
        .now_ms = 10,
        .deadline_ms = 1000,
    };
    const empty = "d4:infod6:lengthi0e4:name1:a12:piece lengthi16384e6:pieces0:ee";
    try session.init(workspace, empty, options);
    try std.testing.expectEqual(Action.ready, session.action());
    try std.testing.expectEqual(@as(u64, 0), session.verified_bytes);
    const private = "d4:infod6:lengthi0e4:name1:a12:piece lengthi16384e" ++
        "6:pieces0:7:privatei1eee";
    try std.testing.expectError(
        error.PrivateTorrentUnsupported,
        session.init(workspace, private, options),
    );
    try std.testing.expectEqual(Action.fail, session.action());
    try std.testing.expectEqual(@as(usize, 0), session.read_destination().len);
    const hybrid = "d4:infod6:lengthi0e12:meta versioni2e4:name1:a" ++
        "12:piece lengthi16384e6:pieces0:ee";
    try std.testing.expectError(error.UnsupportedFormat, session.init(workspace, hybrid, options));
    try std.testing.expectEqual(@as(usize, 0), session.read_destination().len);
}

fn fuzz_seed(_: void, smith: *std.testing.Smith) !void {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try fixture.connect_peer(true);
    var bytes: [512]u8 = undefined;
    const source = if (smith.value(bool))
        try wire.encode(.keepalive, fixture.session.peer.layout, &bytes)
    else
        bytes[0..smith.slice(&bytes)];
    const mode = smith.index(3);
    if (mode == 0) {
        fixture.session.feed(source, 100) catch {
            try std.testing.expectEqual(Action.fail, fixture.session.action());
            return;
        };
        try std.testing.expect(fixture.session.consumed_bytes <= source.len);
        try std.testing.expect(fixture.session.request_count <= requests_max);
        try std.testing.expectEqual(@as(u64, 0), fixture.session.uploaded_bytes);
        return;
    }
    try fixture.interested();
    try fixture.send(.{ .request = .{
        .piece_index = 0,
        .begin_bytes = 0,
        .length_bytes = 16,
    } });
    if (mode == 2) {
        try fixture.acknowledge_read();
    } else @memset(fixture.session.read_destination(), smith.value(u8));
    const borrowed = if (mode == 1)
        fixture.session.read_destination()
    else
        fixture.session.output();
    const kind = fixture.session.borrowed;
    var original: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(borrowed, &original, .{});
    const split = smith.index(source.len + 1);
    for ([_][]const u8{ source[0..split], source[split..] }) |chunk| {
        fixture.session.end_feed(chunk, 100) catch {};
        try std.testing.expect(fixture.session.consumed_bytes <= chunk.len);
        try std.testing.expect(fixture.session.receiver.buffered_bytes <= framing.frame_bytes_max);
        try std.testing.expect(fixture.session.request_count <= requests_max);
        try std.testing.expectEqual(kind, fixture.session.borrowed);
    }
    fixture.session.end_input(100) catch {};
    const ended = fixture.session.action();
    try std.testing.expect(ended == .closed or ended == .fail);
    var actual: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(borrowed, &actual, .{});
    try std.testing.expectEqualSlices(u8, &original, &actual);
    if (mode == 1) {
        fixture.session.ack_read(smith.value(bool), 101) catch {};
    } else fixture.session.ack_output(smith.value(bool), 101) catch {};
    try std.testing.expectEqual(Borrow.none, fixture.session.borrowed);
    try std.testing.expectEqual(ended, fixture.session.action());
    try std.testing.expectEqual(@as(u64, 0), fixture.session.uploaded_bytes);
    try std.testing.expectEqual(@as(usize, 0), fixture.session.output().len);
    try std.testing.expectEqual(@as(usize, 0), fixture.session.read_destination().len);
    std.crypto.hash.sha2.Sha256.hash(borrowed, &actual, .{});
    try std.testing.expectEqualSlices(u8, &original, &actual);
}

test "browser seed: bounded hostile framing EOF borrows and late ACK fuzz" {
    try std.testing.fuzz({}, fuzz_seed, .{});
    if (@import("builtin").fuzz) return;
    for (1..3) |mode| {
        for (0..5) |split| {
            for (0..2) |accepted| {
                var seed: [48]u8 = @splat(0);
                std.mem.writeInt(u64, seed[0..8], 1, .little);
                std.mem.writeInt(u64, seed[8..16], mode, .little);
                const offset: usize = if (mode == 1) 24 else 16;
                std.mem.writeInt(u64, seed[offset..][0..8], split, .little);
                std.mem.writeInt(u64, seed[offset + 8 ..][0..8], accepted, .little);
                var smith: std.testing.Smith = .{ .in = &seed };
                try fuzz_seed({}, &smith);
            }
        }
    }
    for (1..3) |mode| {
        var seed: [64]u8 = @splat(0);
        std.mem.writeInt(u32, seed[8..12], 2, .little);
        std.mem.writeInt(u64, seed[14..22], mode, .little);
        var smith: std.testing.Smith = .{ .in = &seed };
        try fuzz_seed({}, &smith);
    }
}

test "browser seed: failed output is not uploaded and expired read releases only on ACK" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try fixture.connect_peer(false);
    try fixture.interested();
    try fixture.send(.{ .request = .{
        .piece_index = 1,
        .begin_bytes = 0,
        .length_bytes = 3,
    } });
    try fixture.acknowledge_read();
    try std.testing.expectError(error.TransportWriteFailed, fixture.session.ack_output(false, 100));
    try std.testing.expectEqual(@as(u64, 0), fixture.session.uploaded_bytes);
    try fixture.session.init(fixture.workspace, fixture.source[0..fixture.source_length], .{
        .peer_id = @splat(0),
        .now_ms = 100,
        .deadline_ms = 1000,
    });
    const borrowed = fixture.session.read_destination();
    @memset(borrowed, 0x55);
    try std.testing.expectError(error.Timeout, fixture.session.tick(1000));
    try std.testing.expectEqual(Borrow.read, fixture.session.borrowed);
    try std.testing.expect(std.mem.allEqual(u8, borrowed, 0x55));
    try std.testing.expectError(error.Timeout, fixture.session.ack_read(false, 1001));
    try std.testing.expectEqual(Borrow.none, fixture.session.borrowed);
    try fixture.session.init(fixture.workspace, fixture.source[0..fixture.source_length], .{
        .peer_id = @splat(0),
        .now_ms = 100,
        .deadline_ms = 1000,
    });
    try fixture.connect_peer(false);
    try fixture.session.feed("\x00", 100);
    try std.testing.expectError(error.TruncatedFrame, fixture.session.end_input(100));
}

test "browser seed: read-only ranges expose bytes only after per-piece integrity" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    fixture.session = .{};
    try fixture.session.init(fixture.workspace, fixture.source[0..fixture.source_length], .{
        .peer_id = @splat(0),
        .now_ms = 100,
        .deadline_ms = 10000,
        .read_only = true,
    });
    try std.testing.expectEqual(Action.ready, fixture.session.action());
    try std.testing.expectError(error.InvalidEngineRequest, fixture.session.begin_peer(100));
    try std.testing.expectEqual(@as(usize, 0), fixture.session.verified_read().len);
    try fixture.session.begin_verified_read(1, .{ .now_ms = 11000, .timeout_ms = 1000 });
    try std.testing.expectEqual(@as(usize, 0), fixture.session.verified_read().len);
    @memcpy(fixture.session.read_destination(), fixture.data[32768..]);
    try fixture.session.ack_read(true, 11001);
    try std.testing.expectEqualSlices(u8, fixture.data[32768..], fixture.session.verified_read());
    try fixture.session.begin_verified_read(0, .{ .now_ms = 11002, .timeout_ms = 1000 });
    @memset(fixture.session.read_destination(), 0);
    try std.testing.expectError(error.HashMismatch, fixture.session.ack_read(true, 11003));
    try std.testing.expectEqual(@as(usize, 0), fixture.session.verified_read().len);
}

test "browser seed: read-only limits preserve pending storage borrow on cancel" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    fixture.session = .{};
    try fixture.session.init(fixture.workspace, fixture.source[0..fixture.source_length], .{
        .peer_id = @splat(0),
        .now_ms = 100,
        .deadline_ms = 10000,
        .read_only = true,
    });
    try std.testing.expectError(error.InvalidPieceIndex, fixture.session.begin_verified_read(2, .{
        .now_ms = 100,
        .timeout_ms = 1000,
    }));
    try fixture.session.begin_verified_read(0, .{ .now_ms = 100, .timeout_ms = 1000 });
    try std.testing.expectError(error.InputBusy, fixture.session.begin_verified_read(1, .{
        .now_ms = 100,
        .timeout_ms = 1000,
    }));
    const borrowed = fixture.session.read_destination();
    @memset(borrowed, 0x5a);
    fixture.session.cancel();
    try std.testing.expect(std.mem.allEqual(u8, borrowed, 0x5a));
    try std.testing.expectError(error.Canceled, fixture.session.ack_read(true, 101));
    try std.testing.expectEqual(@as(usize, 0), fixture.session.verified_read().len);
}
