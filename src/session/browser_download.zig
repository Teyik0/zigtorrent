const std = @import("std");
const bencode = @import("../bencode.zig");
const metainfo = @import("../torrent/metainfo.zig");
const piece = @import("../torrent/piece.zig");
const wire = @import("../peer/message.zig");
const state = @import("../peer/state.zig");
const handshake = @import("../peer/handshake.zig");
const download = @import("../peer/download_machine.zig");
const metadata = @import("../peer/metadata.zig");
const metadata_download = @import("../peer/metadata_machine.zig");
const extension = @import("../peer/extension.zig");
const framing = @import("../peer/framer.zig");
const browser_metadata = @import("browser_metadata.zig");
const selection = @import("../torrent/selection.zig");

pub const source_bytes_max = 1024 * 1024;
pub const input_bytes_max = 65536;
pub const files_max = 64;
pub const paths_max = 4096;
pub const output_bytes_max = download.pieces_max / 8 + 10;
pub const packets_max = 8388608;
const Nodes = [65536]bencode.Node;

const Buffers = struct {
    bytes: [download.piece_bytes_max]u8,
    received: [download.piece_bytes_max / wire.block_bytes_max]bool,
    available: [download.pieces_max / 8]u8,
    pending: [download.requests_max]?state.Pending,
    output: [output_bytes_max]u8,
    handshake: [handshake.handshake_bytes_len]u8,
};

const scratch_bytes_max = @max(@sizeOf(Nodes), @sizeOf(Buffers));
const scratch_alignment = @max(@alignOf(Nodes), @alignOf(Buffers));

pub const Workspace = struct {
    source: [source_bytes_max]u8,
    files: [files_max]metainfo.File,
    paths: [paths_max]bencode.Span,
    frame: [input_bytes_max]u8,
    metadata_nodes: [512]bencode.Node,
    metadata_received: [64]bool,
    early_available: [download.pieces_max / 8]u8,
    wanted: [download.pieces_max / 8]u8,
    scratch: [scratch_bytes_max]u8 align(scratch_alignment),

    fn nodes(self: *Workspace) *Nodes {
        return @ptrCast(&self.scratch);
    }

    fn buffers(self: *Workspace) *Buffers {
        return @ptrCast(&self.scratch);
    }
};

pub const Action = enum(u32) {
    need_input,
    output,
    store,
    flush,
    complete,
    fail,
    metadata_ready,
    read_existing,
};
const Borrow = enum { none, output, store, flush, metadata, existing };
const Phase = enum { uninitialized, handshake, metadata, transferring, complete, failed };
pub const Options = struct {
    peer_id: [20]u8,
    timeout_ms: u32 = 30000,
    now_ms: u64,
    resume_existing: bool = false,
    files: selection.Files = .{},
};

pub const Session = struct {
    workspace: *Workspace = undefined,
    torrent: metainfo.Torrent = undefined,
    peer: state.Peer = undefined,
    assembler: piece.Assembler = undefined,
    receiver: framing.Framer = undefined,
    metadata_machine: metadata_download.Machine = undefined,
    early: browser_metadata.Early = .{},
    remote_extensions: extension.State = .{},
    phase: Phase = .uninitialized,
    borrowed: Borrow = .none,
    failure: ?anyerror = null,
    handshake_length: u32 = 0,
    output_length: u32 = 0,
    consumed_bytes: u32 = 0,
    current_piece: u32 = 0,
    packets: u32 = 0,
    deadline_ms: u64 = 0,
    last_ms: u64 = 0,
    received_bytes: u64 = 0,
    verified_bytes: u64 = 0,
    written_bytes: u64 = 0,
    resumed_bytes: u64 = 0,
    resume_existing: bool = false,
    resume_checked: bool = false,
    total_bytes: u64 = 0,
    total_pieces: u32 = 0,
    wanted_bytes: u64 = 0,
    files: selection.Files = .{},
    input_closed: bool = false,
    hash_only: bool = false,
    extensions_enabled: bool = false,
    source_length: u32 = 0,
    info_hash: [20]u8 = @splat(0),

    pub fn init(self: *Session, workspace: *Workspace, source: []const u8, options: Options) !void {
        if (self.borrowed != .none) return error.InputBusy;
        self.* = .{
            .workspace = workspace,
            .resume_existing = options.resume_existing,
            .files = options.files,
        };
        self.init_inner(source, options) catch |err| {
            self.poison(err);
            return err;
        };
        self.total_bytes = self.torrent.length_bytes;
        self.total_pieces = self.torrent.piece_count();
        self.source_length = @intCast(source.len);
    }

    pub fn init_hash(
        self: *Session,
        workspace: *Workspace,
        info_hash: [20]u8,
        options: Options,
    ) !void {
        if (self.borrowed != .none) return error.InputBusy;
        self.* = .{
            .workspace = workspace,
            .hash_only = true,
            .resume_existing = options.resume_existing,
            .files = options.files,
        };
        self.init_hash_inner(info_hash, options) catch |err| {
            self.poison(err);
            return err;
        };
    }

    fn init_hash_inner(self: *Session, info_hash: [20]u8, options: Options) !void {
        if (options.timeout_ms == 0 or options.timeout_ms > 60000) return error.InvalidTimeout;
        self.deadline_ms = std.math.add(u64, options.now_ms, options.timeout_ms) catch
            return error.TimeOverflow;
        self.last_ms = options.now_ms;
        self.info_hash = info_hash;
        self.metadata_machine = try metadata_download.Machine.init(.{
            .info_hash = info_hash,
            .now_ms = options.now_ms,
            .deadline_ms = self.deadline_ms,
        }, .{
            .bytes = &self.workspace.source,
            .received = &self.workspace.metadata_received,
            .nodes = self.workspace.nodes(),
        });
        @memset(&self.workspace.early_available, 0);
        self.receiver = try framing.Framer.init(&self.workspace.frame);
        var reserved: [8]u8 = @splat(0);
        reserved[5] = 0x10;
        const encoded = try handshake.encode_handshake(.{
            .info_hash = info_hash,
            .peer_id = options.peer_id,
            .reserved = reserved,
        }, &self.workspace.buffers().output);
        self.phase = .handshake;
        self.set_output(encoded.len);
    }

    fn init_inner(self: *Session, source: []const u8, options: Options) !void {
        if (options.timeout_ms == 0 or options.timeout_ms > 60000) return error.InvalidTimeout;
        if (source.len > source_bytes_max) return error.InputTooLarge;
        self.deadline_ms = std.math.add(u64, options.now_ms, options.timeout_ms) catch
            return error.TimeOverflow;
        self.last_ms = options.now_ms;
        if (source.ptr != self.workspace.source[0..].ptr) {
            if (overlap(source, self.workspace.source[0..source.len]))
                return error.InvalidInputBuffer;
            @memcpy(self.workspace.source[0..source.len], source);
        }
        self.torrent = try metainfo.parse(self.workspace.source[0..source.len], .{
            .nodes = self.workspace.nodes(),
            .files = &self.workspace.files,
            .path_components = &self.workspace.paths,
        });
        const layout = try browser_layout(self.torrent);
        const buffers = self.workspace.buffers();
        self.peer = try state.Peer.init(layout, &buffers.available, &buffers.pending);
        self.receiver = try framing.Framer.init(&self.workspace.frame);
        self.info_hash = self.torrent.info_hash;
        self.phase = .handshake;
        try self.apply_selection();
        if (self.current_piece == layout.piece_count) {
            self.phase = .transferring;
            self.borrowed = .flush;
            return;
        }
        try self.prepare_piece();
        const encoded = try handshake.encode_handshake(.{
            .info_hash = self.torrent.info_hash,
            .peer_id = options.peer_id,
        }, &buffers.output);
        self.set_output(encoded.len);
    }

    pub fn action(self: *const Session) Action {
        if (self.phase == .failed) return .fail;
        if (self.phase == .complete) return .complete;
        return switch (self.borrowed) {
            .none => .need_input,
            .output => .output,
            .store => .store,
            .flush => .flush,
            .metadata => .metadata_ready,
            .existing => .read_existing,
        };
    }

    pub fn output(self: *Session) []const u8 {
        if (self.action() != .output) return &.{};
        return self.workspace.buffers().output[0..self.output_length];
    }

    pub fn stored_piece(self: *const Session) []const u8 {
        if (self.action() != .store) return &.{};
        return self.assembler.verified_bytes() orelse &.{};
    }

    pub fn piece_offset(self: *const Session) u64 {
        if (self.action() != .store) return 0;
        return @as(u64, self.current_piece) * self.torrent.piece_length_bytes;
    }

    pub fn resume_destination(self: *Session) []u8 {
        if (self.action() != .read_existing) return &.{};
        return self.assembler.bytes;
    }

    pub fn resume_offset(self: *const Session) u64 {
        if (self.action() != .read_existing) return 0;
        return @as(u64, self.current_piece) * self.torrent.piece_length_bytes;
    }

    pub fn error_name(self: *const Session) []const u8 {
        return if (self.failure) |err| @errorName(err) else "";
    }

    pub fn feed(self: *Session, bytes: []const u8, now_ms: u64) !void {
        self.consumed_bytes = 0;
        if (self.borrowed != .none and self.phase != .failed) return error.InputBusy;
        self.feed_inner(bytes, now_ms) catch |err| {
            self.poison(err);
            return err;
        };
    }

    fn feed_inner(self: *Session, bytes: []const u8, now_ms: u64) !void {
        try self.check_time(now_ms);
        if (bytes.len > input_bytes_max) return error.InputTooLarge;
        if (overlap(bytes, &self.workspace.frame)) return error.InvalidInputBuffer;
        if (self.phase == .handshake) {
            const count = try self.accept_handshake(bytes);
            self.consumed_bytes = @intCast(count);
            if (self.borrowed != .none) return;
        }
        while (self.consumed_bytes < bytes.len and self.borrowed == .none) {
            const decoded = try self.receiver.feed(bytes[self.consumed_bytes..]);
            self.consumed_bytes += @intCast(decoded.consumed_bytes);
            const frame = decoded.frame orelse break;
            if (self.packets == packets_max) return error.TooManyPackets;
            self.packets += 1;
            if (self.phase == .metadata) {
                try self.accept_metadata_frame(frame);
            } else {
                const message = (try wire.decode(frame, self.peer.layout)).message;
                try self.accept_message(message);
            }
            self.receiver.release();
            if (self.borrowed == .none) try self.advance();
        }
    }

    fn accept_handshake(self: *Session, bytes: []const u8) !usize {
        const buffers = self.workspace.buffers();
        const count = @min(bytes.len, buffers.handshake.len - self.handshake_length);
        @memcpy(buffers.handshake[self.handshake_length..][0..count], bytes[0..count]);
        self.handshake_length += @intCast(count);
        if (self.handshake_length != buffers.handshake.len) return count;
        const decoded = try handshake.decode_handshake(&buffers.handshake, .{
            .info_hash = self.info_hash,
        });
        self.extensions_enabled = handshake.supports_extensions(decoded.handshake.reserved);
        if (self.hash_only) {
            if (!self.extensions_enabled) return error.ExtensionsRequired;
            self.phase = .metadata;
            try self.metadata_next();
            return count;
        }
        self.phase = .transferring;
        try self.prepare_interested();
        return count;
    }

    fn prepare_interested(self: *Session) !void {
        const buffers = self.workspace.buffers();
        const length = self.peer.layout.bitfield_bytes_len();
        var empty: [download.pieces_max / 8]u8 = @splat(0);
        const message: wire.Message = .{ .bitfield = empty[0..length] };
        const first = try wire.encode(message, self.peer.layout, &buffers.output);
        const second = try wire.encode(.interested, self.peer.layout, buffers.output[first.len..]);
        self.peer.local_interested = true;
        self.set_output(first.len + second.len);
    }

    fn machine(self: *Session) download.Machine {
        return .{ .peer = &self.peer, .assembler = &self.assembler };
    }

    fn advance(self: *Session) !void {
        if (self.phase == .metadata) {
            try self.metadata_next();
        } else if (self.phase == .transferring) try self.reserve_requests();
    }

    fn metadata_next(self: *Session) !void {
        var payload: [256]u8 = undefined;
        const message = try self.metadata_machine.next_message(self.last_ms, &payload) orelse
            return;
        const encoded = try wire.encode(
            .{ .extended = message },
            browser_metadata.permissive_layout,
            &self.workspace.buffers().output,
        );
        self.set_output(encoded.len);
    }

    fn accept_metadata_frame(self: *Session, frame: []const u8) !void {
        const message = try self.early.receive(frame, &self.workspace.early_available) orelse
            return;
        if (try self.metadata_machine.receive(message, self.last_ms) == .complete) {
            try self.admit_metadata();
        }
    }

    fn admit_metadata(self: *Session) !void {
        const source = self.metadata_machine.verified_bytes() orelse
            return error.MetadataNotReady;
        const torrent = try metainfo.parse_info(source, .{
            .nodes = self.workspace.nodes(),
            .files = &self.workspace.files,
            .path_components = &self.workspace.paths,
        });
        if (torrent.private_torrent) return error.PrivateTorrentUnsupported;
        const layout = try browser_layout(torrent);
        try self.early.validate(layout, &self.workspace.early_available);
        self.torrent = torrent;
        self.source_length = @intCast(source.len);
        self.total_bytes = torrent.length_bytes;
        self.total_pieces = torrent.piece_count();
        try self.apply_selection();
        self.remote_extensions = self.metadata_machine.remote;
        self.borrowed = .metadata;
    }

    fn apply_selection(self: *Session) !void {
        _ = try selection.piece_mask(self.torrent, self.files, &self.workspace.wanted);
        var wanted_bytes: u64 = 0;
        const count = self.torrent.piece_count();
        for (0..count) |index| {
            if (!self.piece_wanted(@intCast(index))) continue;
            wanted_bytes += (try piece.info(self.torrent, @intCast(index))).length_bytes;
        }
        self.wanted_bytes = wanted_bytes;
        self.current_piece = self.next_wanted(0);
    }

    fn piece_wanted(self: *const Session, index: u32) bool {
        const mask = @as(u8, 0x80) >> @as(u3, @intCast(index % 8));
        return self.workspace.wanted[index / 8] & mask != 0;
    }

    fn next_wanted(self: *const Session, first: u32) u32 {
        const count = self.torrent.piece_count();
        var index = first;
        while (index < count) : (index += 1) {
            if (self.piece_wanted(index)) return index;
        }
        return count;
    }

    fn begin_metadata_transfer(self: *Session) !void {
        const buffers = self.workspace.buffers();
        self.peer = try state.Peer.init(
            try browser_layout(self.torrent),
            &buffers.available,
            &buffers.pending,
        );
        self.peer.extensions_enabled = true;
        self.early.restore(&self.peer, &self.workspace.early_available);
        self.phase = .transferring;
        if (self.current_piece == self.total_pieces) {
            self.borrowed = .flush;
            return;
        }
        try self.prepare_piece();
        try self.prepare_interested();
    }

    fn accept_extension(self: *Session, message: wire.Extended) !void {
        const nodes = &self.workspace.metadata_nodes;
        if (message.id == 0) {
            var remote = self.remote_extensions;
            try remote.apply(message.payload, nodes);
            if (remote.metadata_size) |size| {
                if (size != self.source_length) return error.SizeMismatch;
            }
            self.remote_extensions = remote;
        } else if (message.id == metadata_download.local_id) {
            switch (try metadata.decode(message.payload, nodes)) {
                .request => |index| try self.reject_metadata(index),
                .data => |data| try self.validate_metadata_duplicate(data),
                .reject, .unknown => {},
            }
        }
    }

    fn reject_metadata(self: *Session, index: u32) !void {
        if (self.remote_extensions.metadata_id == 0) return error.MetadataDisabled;
        var payload: [256]u8 = undefined;
        const bytes = try metadata.encode(.{ .reject = index }, &payload);
        const encoded = try wire.encode(.{ .extended = .{
            .id = self.remote_extensions.metadata_id,
            .payload = bytes,
        } }, self.peer.layout, &self.workspace.buffers().output);
        self.set_output(encoded.len);
    }

    fn validate_metadata_duplicate(self: *Session, data: metadata.Data) !void {
        if (data.total_size != self.source_length) return error.SizeMismatch;
        const start = data.piece * metadata.block_bytes;
        if (!std.mem.eql(u8, self.workspace.source[start..][0..data.block.len], data.block))
            return error.ConflictingBlock;
    }

    fn accept_message(self: *Session, message: wire.Message) !void {
        if (message == .extended and self.hash_only) {
            try self.accept_extension(message.extended);
            return;
        }
        if (message == .piece) {
            const length = message.piece.block.len;
            self.received_bytes = std.math.add(u64, self.received_bytes, length) catch
                return error.CounterExhausted;
        }
        _ = try self.machine().receive(message);
        if (self.machine().verified()) {
            self.verified_bytes += self.assembler.piece_info.length_bytes;
            self.borrowed = .store;
        }
    }

    fn prepare_piece(self: *Session) !void {
        self.resume_checked = false;
        const buffers = self.workspace.buffers();
        self.assembler = try piece.Assembler.init(
            try piece.info(self.torrent, self.current_piece),
            &buffers.bytes,
            &buffers.received,
        );
        @memset(&buffers.pending, null);
        _ = try download.Machine.init_from_parts(&self.peer, &self.assembler);
    }

    fn reserve_requests(self: *Session) !void {
        if (self.current_piece == self.torrent.piece_count()) {
            self.borrowed = .flush;
            return;
        }
        if (self.resume_existing and !self.resume_checked) {
            self.borrowed = .existing;
            return;
        }
        var requests: [download.requests_max]wire.Request = undefined;
        const remaining = self.deadline_ms - self.last_ms;
        const reserved = try self.machine().reserve(.{
            .now_ms = self.last_ms,
            .timeout_ms = @intCast(remaining),
        }, &requests);
        if (reserved.len == 0) return;
        const buffers = self.workspace.buffers();
        var length: usize = 0;
        for (reserved) |request| {
            const encoded = try wire.encode(
                .{ .request = request },
                self.peer.layout,
                buffers.output[length..],
            );
            length += encoded.len;
        }
        self.set_output(length);
    }

    fn set_output(self: *Session, length: usize) void {
        self.output_length = @intCast(length);
        self.borrowed = .output;
    }

    pub fn ack_output(self: *Session, success: bool, now_ms: u64) !void {
        return self.ack(.output, success, now_ms);
    }

    pub fn ack_store(self: *Session, success: bool, now_ms: u64) !void {
        return self.ack(.store, success, now_ms);
    }

    pub fn ack_flush(self: *Session, success: bool, now_ms: u64) !void {
        return self.ack(.flush, success, now_ms);
    }

    pub fn ack_metadata(self: *Session, success: bool, now_ms: u64) !void {
        return self.ack(.metadata, success, now_ms);
    }

    fn ack(self: *Session, kind: Borrow, success: bool, now_ms: u64) !void {
        self.ack_inner(kind, success, now_ms) catch |err| {
            self.poison(err);
            return err;
        };
    }

    fn ack_inner(self: *Session, kind: Borrow, success: bool, now_ms: u64) !void {
        if (self.borrowed != kind) return error.InvalidEngineRequest;
        self.borrowed = .none;
        self.output_length = 0;
        if (self.phase == .failed) return self.failure orelse error.SessionFailed;
        if (!success) return switch (kind) {
            .output => error.TransportWriteFailed,
            .store => error.StorageWriteFailed,
            .flush => error.StorageFlushFailed,
            .metadata => error.MetadataRejected,
            .none, .existing => error.InvalidEngineRequest,
        };
        try self.check_time(now_ms);
        if (kind == .metadata) return self.begin_metadata_transfer();
        if (kind == .store) {
            self.written_bytes += self.assembler.piece_info.length_bytes;
            if (self.input_closed) {
                self.current_piece = self.next_wanted(self.current_piece + 1);
                self.borrowed = .flush;
                return;
            }
            try self.finish_piece();
        } else if (kind == .flush) {
            self.phase = .complete;
        } else try self.advance();
    }

    fn finish_piece(self: *Session) !void {
        const encoded = try wire.encode(
            .{ .have = self.current_piece },
            self.peer.layout,
            &self.workspace.buffers().output,
        );
        self.set_output(encoded.len);
        self.current_piece = self.next_wanted(self.current_piece + 1);
        if (self.current_piece < self.total_pieces) try self.prepare_piece();
    }

    pub fn ack_resume(self: *Session, present: bool, now_ms: u64) !void {
        self.ack_resume_inner(present, now_ms) catch |err| {
            self.poison(err);
            return err;
        };
    }

    fn ack_resume_inner(self: *Session, present: bool, now_ms: u64) !void {
        if (self.borrowed != .existing) return error.InvalidEngineRequest;
        self.borrowed = .none;
        try self.check_time(now_ms);
        self.resume_checked = true;
        if (present) {
            const valid = if (piece.verify(self.assembler.piece_info, self.assembler.bytes))
                true
            else |err| switch (err) {
                error.HashMismatch => false,
                else => return err,
            };
            if (valid) {
                const length = self.assembler.piece_info.length_bytes;
                self.verified_bytes += length;
                self.written_bytes += length;
                self.resumed_bytes += length;
                return self.finish_piece();
            }
        }
        try self.advance();
    }

    pub fn end_input(self: *Session, now_ms: u64) !void {
        self.end_input_inner(now_ms) catch |err| {
            self.poison(err);
            return err;
        };
    }

    fn end_input_inner(self: *Session, now_ms: u64) !void {
        if (self.phase == .complete) return;
        try self.check_time(now_ms);
        if (self.phase == .metadata and self.borrowed == .metadata and
            self.source_length != 0 and self.total_pieces == 0)
        {
            self.input_closed = true;
            return;
        }
        if (self.phase != .transferring or self.verified_bytes != self.wanted_bytes)
            return error.EndOfStream;
        self.input_closed = true;
        switch (self.borrowed) {
            .store => {
                const next = self.next_wanted(self.current_piece + 1);
                if (next != self.total_pieces) return error.EndOfStream;
            },
            .output => {
                if (self.current_piece != self.total_pieces) return error.EndOfStream;
                self.output_length = 0;
                self.borrowed = .flush;
            },
            .flush => {},
            .none => {
                if (self.current_piece != self.total_pieces) return error.EndOfStream;
                self.borrowed = .flush;
            },
            .metadata, .existing => return error.EndOfStream,
        }
    }

    pub fn tick(self: *Session, now_ms: u64) !void {
        self.tick_inner(now_ms) catch |err| {
            self.poison(err);
            return err;
        };
    }

    fn tick_inner(self: *Session, now_ms: u64) !void {
        if (self.phase == .complete) return;
        try self.check_time(now_ms);
        if (self.borrowed == .none) try self.advance();
    }

    fn check_time(self: *Session, now_ms: u64) !void {
        if (self.phase == .failed) return self.failure orelse error.SessionFailed;
        if (self.phase == .uninitialized or self.phase == .complete) {
            return error.InvalidEngineRequest;
        }
        if (now_ms < self.last_ms) return error.ClockWentBackwards;
        if (now_ms >= self.deadline_ms) return error.Timeout;
        self.last_ms = now_ms;
    }

    pub fn cancel(self: *Session) void {
        self.poison(error.Canceled);
    }

    pub fn poison(self: *Session, failure: anyerror) void {
        if (self.phase != .failed) self.failure = failure;
        self.phase = .failed;
        self.output_length = 0;
    }
};

fn browser_layout(torrent: metainfo.Torrent) !wire.Layout {
    if (torrent.piece_length_bytes > download.piece_bytes_max) return error.PieceTooLarge;
    if (torrent.piece_count() > download.pieces_max) return error.TooManyPieces;
    const remainder = torrent.length_bytes % torrent.piece_length_bytes;
    const last_length = if (remainder == 0) torrent.piece_length_bytes else remainder;
    const layout: wire.Layout = .{
        .piece_count = torrent.piece_count(),
        .piece_length_bytes = @intCast(torrent.piece_length_bytes),
        .last_piece_length_bytes = if (torrent.length_bytes == 0) 0 else @intCast(last_length),
    };
    try layout.validate();
    return layout;
}

fn overlap(left: []const u8, right: []const u8) bool {
    if (left.len == 0 or right.len == 0) return false;
    const first = @intFromPtr(left.ptr);
    const second = @intFromPtr(right.ptr);
    return if (first <= second) second - first < left.len else first - second < right.len;
}

const Fixture = struct {
    workspace: *Workspace,
    session: Session = .{},
    source: [512]u8 = undefined,
    source_length: usize = 0,
    data: [32771]u8 = undefined,

    fn init(self: *Fixture) !void {
        self.workspace = try std.testing.allocator.create(Workspace);
        errdefer std.testing.allocator.destroy(self.workspace);
        self.session = .{};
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
            .timeout_ms = 3000,
        });
    }

    fn deinit(self: *Fixture) void {
        std.testing.allocator.destroy(self.workspace);
    }

    fn restart(self: *Fixture, now_ms: u64) !void {
        try self.session.init(self.workspace, self.workspace.source[0..self.source_length], .{
            .peer_id = @splat(0x41),
            .now_ms = now_ms,
        });
    }

    fn hello(self: *Fixture) !void {
        try std.testing.expectEqual(Action.output, self.session.action());
        const hash = self.session.torrent.info_hash;
        _ = try handshake.decode_handshake(self.session.output(), .{
            .info_hash = hash,
            .peer_id = @splat(0x41),
        });
        try self.session.ack_output(true, 101);
        var bytes: [68]u8 = undefined;
        _ = try handshake.encode_handshake(
            .{ .info_hash = hash, .peer_id = @splat(0x42) },
            &bytes,
        );
        for (bytes) |byte| try self.session.feed(&.{byte}, 101);
        const output = self.session.output();
        const first = (try wire.decode(output[0..6], self.session.peer.layout)).message;
        if (first != .bitfield) return error.TestUnexpectedResult;
        try std.testing.expectEqualSlices(u8, "\x00", first.bitfield);
        const second = (try wire.decode(output[6..], self.session.peer.layout)).message;
        try std.testing.expect(second == .interested);
        try self.session.ack_output(true, 101);
    }

    fn ready(self: *Fixture) !void {
        try self.hello();
        var bytes: [16]u8 = undefined;
        const first = try wire.encode(.{ .bitfield = "\xc0" }, self.session.peer.layout, &bytes);
        const second = try wire.encode(.unchoke, self.session.peer.layout, bytes[first.len..]);
        try self.session.feed(bytes[0 .. first.len + second.len], 102);
        try std.testing.expectEqual(@as(u32, 11), self.session.consumed_bytes);
        try std.testing.expectEqual(@as(usize, 34), self.session.output().len);
        const first_request = self.session.output()[0..17];
        const request = (try wire.decode(first_request, self.session.peer.layout)).message;
        if (request != .request) return error.TestUnexpectedResult;
        try std.testing.expectEqual(@as(u32, 0), request.request.piece_index);
        try std.testing.expectEqual(@as(u32, 0), request.request.begin_bytes);
        try self.session.ack_output(true, 102);
    }

    fn block(self: *Fixture, index: u32, begin: u32, bytes: []const u8) !void {
        var frame: [wire.block_bytes_max + 13]u8 = undefined;
        const encoded = try wire.encode(.{ .piece = .{
            .piece_index = index,
            .begin_bytes = begin,
            .block = bytes,
        } }, self.session.peer.layout, &frame);
        try self.session.feed(encoded, 103);
    }

    fn store_first(self: *Fixture) !void {
        try self.ready();
        try self.block(0, 16384, self.data[16384..32768]);
        try self.block(0, 0, self.data[0..16384]);
        try std.testing.expectEqual(Action.store, self.session.action());
    }

    fn store_last(self: *Fixture) !void {
        try self.store_first();
        try self.session.ack_store(true, 103);
        try self.session.ack_output(true, 103);
        try self.session.ack_output(true, 103);
        try self.block(1, 0, self.data[32768..]);
        try std.testing.expectEqual(Action.store, self.session.action());
    }

    fn hash_hello(self: *Fixture, raw: []const u8) !void {
        try self.session.ack_output(true, 100);
        var hash: [20]u8 = undefined;
        std.crypto.hash.Sha1.hash(raw, &hash, .{});
        try self.session.init_hash(self.workspace, hash, .{
            .peer_id = @splat(0x41),
            .now_ms = 100,
            .timeout_ms = 3000,
        });
        const decoded_hello = try handshake.decode_handshake(self.session.output(), .{
            .info_hash = hash,
        });
        try std.testing.expect(handshake.supports_extensions(decoded_hello.handshake.reserved));
        try self.session.ack_output(true, 100);
        var reserved: [8]u8 = @splat(0);
        reserved[5] = 0x10;
        var bytes: [68]u8 = undefined;
        _ = try handshake.encode_handshake(.{
            .info_hash = hash,
            .peer_id = @splat(0x42),
            .reserved = reserved,
        }, &bytes);
        for (bytes) |byte| try self.session.feed(&.{byte}, 100);
        const decoded = try wire.decode(self.session.output(), browser_metadata.permissive_layout);
        try std.testing.expectEqual(@as(u8, 0), decoded.message.extended.id);
        try self.session.ack_output(true, 100);
    }

    fn metadata_negotiate(self: *Fixture, size: usize) !void {
        var payload: [128]u8 = undefined;
        const encoded = try extension.encode_handshake(.{
            .metadata_id = 7,
            .metadata_size = @intCast(size),
        }, &payload);
        try self.extended(0, encoded);
        try std.testing.expectEqual(Action.output, self.session.action());
        const decoded = try wire.decode(self.session.output(), browser_metadata.permissive_layout);
        try std.testing.expectEqual(@as(u8, 7), decoded.message.extended.id);
        try self.session.ack_output(true, 100);
    }

    fn extended(self: *Fixture, id: u8, payload: []const u8) !void {
        var frame: [framing.frame_bytes_max]u8 = undefined;
        const bytes = try wire.encode(
            .{ .extended = .{ .id = id, .payload = payload } },
            browser_metadata.permissive_layout,
            &frame,
        );
        try self.session.feed(bytes, @max(100, self.session.last_ms));
    }

    fn metadata_block(self: *Fixture, raw: []const u8, index: u32) !void {
        var payload: [metadata.block_bytes + metadata.header_bytes_max]u8 = undefined;
        const start = index * metadata.block_bytes;
        const bytes = try metadata.encode(.{ .data = .{
            .piece = index,
            .total_size = @intCast(raw.len),
            .block = raw[start..@min(raw.len, start + metadata.block_bytes)],
        } }, &payload);
        try self.extended(metadata_download.local_id, bytes);
    }
};

test "browser download: fragmented handshake and reordered blocks reach flush and complete" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    @memset(&fixture.source, 0);
    try fixture.store_first();
    try std.testing.expectEqualSlices(
        u8,
        fixture.data[0..32768],
        fixture.session.stored_piece(),
    );
    try std.testing.expectEqual(@as(u64, 0), fixture.session.piece_offset());
    try std.testing.expectEqual(@as(u64, 32768), fixture.session.verified_bytes);
    try std.testing.expectEqual(@as(u64, 0), fixture.session.written_bytes);
    try std.testing.expectError(error.InputBusy, fixture.session.feed("blocked", 103));
    try std.testing.expectEqual(Action.store, fixture.session.action());
    try fixture.session.ack_store(true, 103);
    const have = (try wire.decode(fixture.session.output(), fixture.session.peer.layout)).message;
    if (have != .have) return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u32, 0), have.have);
    try fixture.session.ack_output(true, 103);
    const output = fixture.session.output();
    const request = (try wire.decode(output, fixture.session.peer.layout)).message;
    if (request != .request) return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u32, 1), request.request.piece_index);
    try std.testing.expectEqual(@as(u32, 3), request.request.length_bytes);
    try fixture.session.ack_output(true, 103);
    try fixture.block(1, 0, fixture.data[32768..]);
    try std.testing.expectEqual(@as(u64, 32768), fixture.session.piece_offset());
    try std.testing.expectEqualSlices(u8, fixture.data[32768..], fixture.session.stored_piece());
    try fixture.session.ack_store(true, 103);
    try fixture.session.ack_output(true, 103);
    try std.testing.expectEqual(Action.flush, fixture.session.action());
    try std.testing.expectEqual(@as(u64, 32771), fixture.session.written_bytes);
    try fixture.session.ack_flush(true, 103);
    try std.testing.expectEqual(Action.complete, fixture.session.action());
}

test "browser download: concatenated frames stop exactly at a borrowed store action" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try fixture.ready();
    var bytes: [32798]u8 = undefined;
    const first = try wire.encode(.{ .piece = .{
        .piece_index = 0,
        .begin_bytes = 0,
        .block = fixture.data[0..16384],
    } }, fixture.session.peer.layout, &bytes);
    const second = try wire.encode(.{ .piece = .{
        .piece_index = 0,
        .begin_bytes = 16384,
        .block = fixture.data[16384..32768],
    } }, fixture.session.peer.layout, bytes[first.len..]);
    const tail = bytes[first.len + second.len ..];
    const last = try wire.encode(.keepalive, fixture.session.peer.layout, tail);
    try fixture.session.feed(bytes[0 .. first.len + second.len + last.len], 103);
    try std.testing.expectEqual(Action.store, fixture.session.action());
    const consumed: u32 = @intCast(first.len + second.len);
    try std.testing.expectEqual(consumed, fixture.session.consumed_bytes);
    try std.testing.expectEqualSlices(
        u8,
        fixture.data[0..32768],
        fixture.session.stored_piece(),
    );
}

test "browser download: canceled borrow prevents reuse until its ACK" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try fixture.store_first();
    const borrowed = fixture.session.stored_piece();
    fixture.session.cancel();
    try std.testing.expectEqual(Action.fail, fixture.session.action());
    try std.testing.expectEqual(@as(usize, 0), fixture.session.stored_piece().len);
    try std.testing.expectError(error.InputBusy, fixture.restart(104));
    try std.testing.expectEqualSlices(u8, fixture.data[0..32768], borrowed);
    try std.testing.expectError(error.Canceled, fixture.session.ack_store(true, 104));
    try fixture.restart(104);
    try std.testing.expectEqual(Action.output, fixture.session.action());
}

test "browser download: I O failures invalidate actions and block completion" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try fixture.store_first();
    try std.testing.expectError(error.StorageWriteFailed, fixture.session.ack_store(false, 103));
    try std.testing.expectEqual(@as(u64, 0), fixture.session.written_bytes);
    try std.testing.expectEqual(Action.fail, fixture.session.action());
    try std.testing.expectEqual(@as(usize, 0), fixture.session.output().len);
    try std.testing.expectEqual(@as(usize, 0), fixture.session.stored_piece().len);
    try fixture.restart(104);
    try std.testing.expectError(error.TransportWriteFailed, fixture.session.ack_output(false, 104));
    try std.testing.expectEqualStrings("TransportWriteFailed", fixture.session.error_name());
}

test "browser download: empty torrent waits for successful flush and reports flush failure" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const source = "d4:infod6:lengthi0e4:name1:a12:piece lengthi16384e6:pieces0:ee";
    var session: Session = .{};
    try session.init(workspace, source, .{ .peer_id = @splat(1), .now_ms = 0 });
    try std.testing.expectEqual(Action.flush, session.action());
    try std.testing.expectEqual(@as(usize, 0), session.output().len);
    try std.testing.expectError(error.StorageFlushFailed, session.ack_flush(false, 0));
    try std.testing.expectEqual(Action.fail, session.action());
    try session.init(workspace, source, .{ .peer_id = @splat(1), .now_ms = 1 });
    try session.ack_flush(true, 1);
    try std.testing.expectEqual(Action.complete, session.action());
}

test "browser download: hostile handshake lengths clocks and deadlines fail with bounded state" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try std.testing.expectError(error.Timeout, fixture.session.tick(3100));
    try std.testing.expectEqual(Action.fail, fixture.session.action());
    try std.testing.expectError(error.Timeout, fixture.session.ack_output(true, 3100));
    try fixture.restart(100);
    try std.testing.expectError(error.ClockWentBackwards, fixture.session.tick(99));
    try std.testing.expectError(error.ClockWentBackwards, fixture.session.ack_output(true, 100));
    try fixture.restart(100);
    try fixture.session.ack_output(true, 100);
    var invalid: [68]u8 = undefined;
    _ = try handshake.encode_handshake(.{ .info_hash = @splat(0), .peer_id = @splat(2) }, &invalid);
    try std.testing.expectError(error.InfoHashMismatch, fixture.session.feed(&invalid, 101));
    try std.testing.expectEqual(Action.fail, fixture.session.action());
}

test "browser download: corrupt blocks oversized frames and aliased inputs poison without storage" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try fixture.ready();
    try fixture.block(0, 0, fixture.data[0..16384]);
    fixture.data[16384] ^= 1;
    try std.testing.expectError(
        error.HashMismatch,
        fixture.block(0, 16384, fixture.data[16384..32768]),
    );
    try std.testing.expectEqual(Action.fail, fixture.session.action());
    try std.testing.expectEqual(@as(u64, 0), fixture.session.written_bytes);
    try std.testing.expectEqual(@as(usize, 0), fixture.session.stored_piece().len);
    try fixture.restart(100);
    try fixture.hello();
    try std.testing.expectError(
        error.MessageTooLarge,
        fixture.session.feed("\xff\xff\xff\xff", 102),
    );
    try fixture.restart(100);
    try fixture.session.ack_output(true, 100);
    const aliased = fixture.workspace.frame[0..4];
    try std.testing.expectError(error.InvalidInputBuffer, fixture.session.feed(aliased, 101));
}

test "browser download: admission memory and timestamp bounds fail before transfer" {
    try std.testing.expect(@sizeOf(Workspace) < 6 * 1024 * 1024);
    var session: Session = .{};
    try std.testing.expectError(error.InvalidTimeout, session.init(undefined, &.{}, .{
        .peer_id = @splat(1),
        .timeout_ms = 0,
        .now_ms = 0,
    }));
    try std.testing.expectEqual(Action.fail, session.action());
    try std.testing.expectError(error.TimeOverflow, session.init(undefined, &.{}, .{
        .peer_id = @splat(1),
        .timeout_ms = 10,
        .now_ms = std.math.maxInt(u64) - 1,
    }));
    const oversized = try std.testing.allocator.alloc(u8, source_bytes_max + 1);
    defer std.testing.allocator.free(oversized);
    try std.testing.expectError(error.InputTooLarge, session.init(undefined, oversized, .{
        .peer_id = @splat(1),
        .now_ms = 0,
    }));
}

test "browser download: piece bytes may arrive one byte at a time without losing framing" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try fixture.ready();
    var frame: [16397]u8 = undefined;
    const encoded = try wire.encode(.{ .piece = .{
        .piece_index = 0,
        .begin_bytes = 0,
        .block = fixture.data[0..16384],
    } }, fixture.session.peer.layout, &frame);
    for (encoded) |byte| {
        try fixture.session.feed(&.{byte}, 103);
        try std.testing.expectEqual(@as(u32, 1), fixture.session.consumed_bytes);
    }
    try std.testing.expectEqual(@as(u32, 1), fixture.session.assembler.received_count);
    try fixture.block(0, 16384, fixture.data[16384..32768]);
    try std.testing.expectEqual(Action.store, fixture.session.action());
}

test "browser download: packet quota input capacity and source overlap reject explicitly" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try fixture.hello();
    fixture.session.packets = packets_max;
    try std.testing.expectError(
        error.TooManyPackets,
        fixture.session.feed("\x00\x00\x00\x00", 102),
    );
    try fixture.restart(100);
    try fixture.session.ack_output(true, 100);
    var oversized: [input_bytes_max + 1]u8 = undefined;
    try std.testing.expectError(error.InputTooLarge, fixture.session.feed(&oversized, 101));
    const shifted = fixture.workspace.source[1..fixture.source_length];
    try std.testing.expectError(error.InvalidInputBuffer, fixture.session.init(
        fixture.workspace,
        shifted,
        .{ .peer_id = @splat(1), .now_ms = 100 },
    ));
}

const FuzzContext = struct { workspace: *Workspace, source: []const u8 };

test "browser download: bounded fuzzed framing cannot reuse pending actions or exceed input" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try fixture.session.ack_output(true, 100);
    fixture.session.cancel();
    try std.testing.fuzz(FuzzContext{
        .workspace = fixture.workspace,
        .source = fixture.source[0..fixture.source_length],
    }, fuzz_browser, .{});
}

fn drain_simulated(session: *Session) !void {
    for (0..32) |_| switch (session.action()) {
        .output => try session.ack_output(true, 100),
        .store => try session.ack_store(true, 100),
        .flush => try session.ack_flush(true, 100),
        .metadata_ready => try session.ack_metadata(true, 100),
        .read_existing => try session.ack_resume(false, 100),
        .need_input, .complete, .fail => return,
    };
    return error.ActionLimitExceeded;
}

fn fuzz_browser(context: FuzzContext, smith: *std.testing.Smith) !void {
    var session: Session = .{};
    const hash_only = smith.value(bool);
    const resume_existing = smith.value(bool);
    var expected_hash: [20]u8 = undefined;
    const raw = context.source[7 .. context.source.len - 1];
    std.crypto.hash.Sha1.hash(raw, &expected_hash, .{});
    if (hash_only) {
        try session.init_hash(context.workspace, expected_hash, .{
            .peer_id = @splat(1),
            .now_ms = 100,
            .resume_existing = resume_existing,
        });
    } else try session.init(context.workspace, context.source, .{
        .peer_id = @splat(1),
        .now_ms = 100,
        .resume_existing = resume_existing,
    });
    try session.ack_output(true, 100);
    if (smith.value(bool)) {
        var hello: [68]u8 = undefined;
        var reserved: [8]u8 = @splat(0);
        if (hash_only) reserved[5] = 0x10;
        _ = try handshake.encode_handshake(.{
            .info_hash = expected_hash,
            .peer_id = @splat(2),
            .reserved = reserved,
        }, &hello);
        try session.feed(&hello, 100);
        try drain_simulated(&session);
        if (hash_only and smith.value(bool)) try fuzz_admit_metadata(&session, raw);
    }
    var bytes: [512]u8 = undefined;
    const length = smith.index(bytes.len + 1);
    for (bytes[0..length]) |*byte| byte.* = smith.value(u8);
    var offset: usize = 0;
    while (offset < length and session.action() == .need_input) {
        const end = @min(length, offset + 1 + smith.index(17));
        session.feed(bytes[offset..end], 100) catch |err| {
            try std.testing.expect(err == error.InputBusy or session.action() == .fail);
            break;
        };
        try std.testing.expect(session.consumed_bytes <= end - offset);
        if (session.consumed_bytes == 0) break;
        offset += session.consumed_bytes;
        try drain_simulated(&session);
    }
    if (session.action() != .fail and session.action() != .complete) {
        if (smith.value(bool)) {
            session.end_input(100) catch |err| try std.testing.expectEqual(error.EndOfStream, err);
        } else {
            session.tick(30100) catch |err| try std.testing.expectEqual(error.Timeout, err);
        }
        try std.testing.expectEqual(Action.fail, session.action());
    }
    const admitted = session.source_length != 0;
    try std.testing.expectEqual(@as(u64, if (admitted) 32771 else 0), session.total_bytes);
    try std.testing.expectEqual(@as(u32, if (admitted) 2 else 0), session.total_pieces);
}

fn fuzz_admit_metadata(session: *Session, raw: []const u8) !void {
    var payload: [1024]u8 = undefined;
    var bytes: [2048]u8 = undefined;
    const hello = try extension.encode_handshake(.{
        .metadata_id = 7,
        .metadata_size = @intCast(raw.len),
    }, &payload);
    const first = try wire.encode(
        .{ .extended = .{ .id = 0, .payload = hello } },
        browser_metadata.permissive_layout,
        &bytes,
    );
    try session.feed(first, 100);
    try drain_simulated(session);
    const data = try metadata.encode(.{ .data = .{
        .piece = 0,
        .total_size = @intCast(raw.len),
        .block = raw,
    } }, &payload);
    const second = try wire.encode(
        .{ .extended = .{ .id = 1, .payload = data } },
        browser_metadata.permissive_layout,
        &bytes,
    );
    try session.feed(second, 100);
    try drain_simulated(session);
}

test "browser download: seeded framing corpus covers ten thousand bounded mutations" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try fixture.session.ack_output(true, 100);
    fixture.session.cancel();
    const context: FuzzContext = .{
        .workspace = fixture.workspace,
        .source = fixture.source[0..fixture.source_length],
    };
    var generator = std.Random.Xoshiro256.init(0xb052_2026_0001);
    var bytes: [1024]u8 = undefined;
    for (0..10000) |_| {
        generator.random().bytes(&bytes);
        var smith: std.testing.Smith = .{ .in = &bytes };
        try fuzz_browser(context, &smith);
    }
}

test "browser download: EOF during final store preserves its borrow and waits for flush" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try fixture.store_last();
    const borrowed = fixture.session.stored_piece();
    try fixture.session.end_input(103);
    try std.testing.expectEqual(Action.store, fixture.session.action());
    try std.testing.expectEqualSlices(u8, fixture.data[32768..], borrowed);
    try std.testing.expectEqual(@as(u64, 32768), fixture.session.written_bytes);
    try fixture.session.ack_store(true, 103);
    try std.testing.expectEqual(Action.flush, fixture.session.action());
    try std.testing.expectEqual(@as(usize, 0), fixture.session.output().len);
    try std.testing.expectEqual(@as(u64, 32771), fixture.session.written_bytes);
    try fixture.session.end_input(103);
    try std.testing.expectEqual(Action.flush, fixture.session.action());
    try fixture.session.ack_flush(true, 103);
    try std.testing.expectEqual(Action.complete, fixture.session.action());
    try fixture.session.end_input(104);
}

test "browser download: EOF discards only final HAVE and never substitutes for flush ACK" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try fixture.store_last();
    try fixture.session.ack_store(true, 103);
    const have = (try wire.decode(fixture.session.output(), fixture.session.peer.layout)).message;
    if (have != .have) return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u32, 1), have.have);
    try fixture.session.end_input(103);
    try std.testing.expectEqual(Action.flush, fixture.session.action());
    try std.testing.expectEqual(@as(usize, 0), fixture.session.output().len);
    try std.testing.expectError(error.StorageFlushFailed, fixture.session.ack_flush(false, 103));
    try std.testing.expectEqual(Action.fail, fixture.session.action());
    try std.testing.expectEqual(@as(u64, 32771), fixture.session.total_bytes);
    try std.testing.expectEqual(@as(u32, 2), fixture.session.total_pieces);
}

test "browser download: premature EOF and clock errors remain terminal and sticky" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try fixture.store_first();
    const borrowed = fixture.session.stored_piece();
    try std.testing.expectError(error.EndOfStream, fixture.session.end_input(103));
    try std.testing.expectEqual(Action.fail, fixture.session.action());
    try std.testing.expectEqualSlices(u8, fixture.data[0..32768], borrowed);
    try std.testing.expectEqual(@as(u64, 32771), fixture.session.total_bytes);
    try std.testing.expectError(error.EndOfStream, fixture.session.tick(99));
    try std.testing.expectError(error.EndOfStream, fixture.session.ack_store(true, 104));
    try fixture.restart(100);
    try fixture.store_last();
    try std.testing.expectError(error.ClockWentBackwards, fixture.session.end_input(102));
    try std.testing.expectError(error.ClockWentBackwards, fixture.session.ack_store(true, 103));
}

test "browser download: admitted counters survive cancel and invalid init resets them" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try fixture.store_last();
    fixture.session.cancel();
    try std.testing.expectEqual(@as(u64, 32771), fixture.session.total_bytes);
    try std.testing.expectEqual(@as(u32, 2), fixture.session.total_pieces);
    try std.testing.expectEqual(@as(u64, 32771), fixture.session.verified_bytes);
    try std.testing.expectEqual(@as(u64, 32768), fixture.session.written_bytes);
    try std.testing.expectError(error.Canceled, fixture.session.ack_store(true, 103));
    try std.testing.expectError(error.InvalidTimeout, fixture.session.init(
        fixture.workspace,
        &.{},
        .{ .peer_id = @splat(1), .now_ms = 104, .timeout_ms = 0 },
    ));
    try std.testing.expectEqual(@as(u64, 0), fixture.session.total_bytes);
    try std.testing.expectEqual(@as(u32, 0), fixture.session.total_pieces);
}

test "browser download: magnet metadata ACK gates data and preserves early state on one handshake" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const raw = fixture.source[7 .. fixture.source_length - 1];
    try fixture.hash_hello(raw);
    try std.testing.expectEqual(@as(u32, 0), fixture.session.source_length);
    try fixture.session.feed("\x00\x00\x00\x02\x05\xc0\x00\x00\x00\x01\x01", 100);
    try fixture.metadata_negotiate(raw.len);
    try fixture.metadata_block(raw, 0);
    try std.testing.expectEqual(Action.metadata_ready, fixture.session.action());
    try std.testing.expectEqual(@as(u32, @intCast(raw.len)), fixture.session.source_length);
    try std.testing.expectEqual(@as(u64, 32771), fixture.session.total_bytes);
    try std.testing.expectEqualSlices(u8, raw, try fixture.session.torrent.info_bytes());
    try std.testing.expectError(error.InputBusy, fixture.session.feed("ignored", 100));
    try std.testing.expectEqual(@as(u64, 0), fixture.session.received_bytes);
    @memset(&fixture.source, 0);
    try fixture.session.ack_metadata(true, 100);
    const initial = fixture.session.output();
    try std.testing.expectEqual(@as(usize, 11), initial.len);
    try std.testing.expectEqual(@as(u8, 5), initial[4]);
    try std.testing.expectEqual(@as(u8, 2), initial[10]);
    try fixture.session.ack_output(true, 100);
    try std.testing.expectEqual(@as(usize, 34), fixture.session.output().len);
    try fixture.session.ack_output(true, 100);
    try fixture.block(0, 0, fixture.data[0..16384]);
    try fixture.extended(0, "d1:md11:ut_metadatai9eee");
    try std.testing.expectEqualSlices(
        u8,
        fixture.data[0..16384],
        fixture.workspace.buffers().bytes[0..16384],
    );
    try fixture.block(0, 16384, fixture.data[16384..32768]);
    try fixture.session.ack_store(true, 103);
    try fixture.session.ack_output(true, 103);
    try fixture.session.ack_output(true, 103);
    try fixture.block(1, 0, fixture.data[32768..]);
    try fixture.session.end_input(103);
    try fixture.session.ack_store(true, 103);
    try std.testing.expectEqual(Action.flush, fixture.session.action());
    try fixture.session.ack_flush(true, 103);
    try std.testing.expectEqual(Action.complete, fixture.session.action());
}

test "browser download: metadata borrowed catalogue survives cancel until metadata ACK" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const raw = fixture.source[7 .. fixture.source_length - 1];
    try fixture.hash_hello(raw);
    try fixture.metadata_negotiate(raw.len);
    try fixture.metadata_block(raw, 0);
    const borrowed = try fixture.session.torrent.info_bytes();
    fixture.session.cancel();
    try std.testing.expectEqualSlices(u8, raw, borrowed);
    try std.testing.expectError(error.InputBusy, fixture.session.init_hash(
        fixture.workspace,
        @splat(1),
        .{ .peer_id = @splat(1), .now_ms = 100 },
    ));
    try std.testing.expectError(error.Canceled, fixture.session.ack_metadata(true, 100));
    try fixture.session.init_hash(fixture.workspace, @splat(1), .{
        .peer_id = @splat(1),
        .now_ms = 100,
    });
    try std.testing.expectEqual(@as(u32, 0), fixture.session.source_length);
    try std.testing.expectEqual(@as(u64, 0), fixture.session.total_bytes);
}

test "browser download: authenticated private and v2 metadata never admit catalogue or data" {
    const sources = [_][]const u8{
        "d6:lengthi0e4:name1:a12:piece lengthi16384e6:pieces0:7:privatei1ee",
        "d12:meta versioni2ee",
    };
    const failures = [_]anyerror{ error.PrivateTorrentUnsupported, error.UnsupportedFormat };
    for (sources, failures) |raw, failure| {
        var fixture: Fixture = undefined;
        try fixture.init();
        defer fixture.deinit();
        try fixture.hash_hello(raw);
        try fixture.metadata_negotiate(raw.len);
        try std.testing.expectError(failure, fixture.metadata_block(raw, 0));
        try std.testing.expectEqual(Action.fail, fixture.session.action());
        try std.testing.expectEqual(@as(u64, 0), fixture.session.total_bytes);
        try std.testing.expectEqual(@as(u64, 0), fixture.session.written_bytes);
        try std.testing.expectEqual(@as(u32, 0), fixture.session.source_length);
    }
}

test "browser download: early have index and bitfield padding reject after hash before ACK" {
    const prefixes = [_][]const u8{
        "\x00\x00\x00\x05\x04\x00\x00\x00\x02",
        "\x00\x00\x00\x02\x05\xc1",
        "\x00\x00\x00\x03\x05\xc0\x00",
    };
    const failures = [_]anyerror{
        error.InvalidPieceIndex, error.InvalidBitfield, error.InvalidBitfield,
    };
    for (prefixes, failures) |prefix, failure| {
        var fixture: Fixture = undefined;
        try fixture.init();
        defer fixture.deinit();
        const raw = fixture.source[7 .. fixture.source_length - 1];
        try fixture.hash_hello(raw);
        try fixture.session.feed(prefix, 100);
        try fixture.metadata_negotiate(raw.len);
        try std.testing.expectError(failure, fixture.metadata_block(raw, 0));
        try std.testing.expectEqual(Action.fail, fixture.session.action());
        try std.testing.expectEqual(@as(u32, 0), fixture.session.source_length);
    }
}

test "browser download: metadata corruption rejection missing extension and deadline are terminal" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    var raw: [128]u8 = undefined;
    const source = fixture.source[7 .. fixture.source_length - 1];
    @memcpy(raw[0..source.len], source);
    try fixture.hash_hello(source);
    try fixture.metadata_negotiate(source.len);
    raw[8] ^= 1;
    try std.testing.expectError(error.HashMismatch, fixture.metadata_block(raw[0..source.len], 0));
    try std.testing.expectEqual(@as(u32, 0), fixture.session.source_length);
    try fixture.session.init_hash(fixture.workspace, @splat(1), .{
        .peer_id = @splat(1),
        .now_ms = 100,
    });
    try fixture.session.ack_output(true, 100);
    var bytes: [68]u8 = undefined;
    _ = try handshake.encode_handshake(.{ .info_hash = @splat(1), .peer_id = @splat(2) }, &bytes);
    try std.testing.expectError(error.ExtensionsRequired, fixture.session.feed(&bytes, 100));
    try fixture.session.init_hash(fixture.workspace, @splat(1), .{
        .peer_id = @splat(1),
        .now_ms = 100,
        .timeout_ms = 10,
    });
    try fixture.session.ack_output(true, 100);
    try std.testing.expectError(error.Timeout, fixture.session.tick(110));
    try std.testing.expectError(error.Timeout, fixture.session.tick(99));
}

test "browser download: multi block metadata and large parse scratch stay independent of framing" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const original = fixture.source[7 .. fixture.source_length - 1];
    var raw: [22000]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&raw);
    try writer.writeAll(original[0 .. original.len - 1]);
    try writer.writeAll("1:xl");
    for (0..700) |_| try writer.writeAll("i0e");
    try writer.writeAll("17000:");
    try writer.splatByteAll(0, 17000);
    try writer.writeAll("ee");
    const source = writer.buffered();
    try fixture.hash_hello(source);
    try fixture.session.feed("\x00\x00\x00\x02\x05\xc0", 100);
    try fixture.metadata_negotiate(source.len);
    try fixture.metadata_block(source, 0);
    try std.testing.expectEqual(Action.output, fixture.session.action());
    try fixture.session.ack_output(true, 100);
    try fixture.metadata_block(source, 1);
    try std.testing.expectEqual(Action.metadata_ready, fixture.session.action());
    try std.testing.expectEqualSlices(u8, source, try fixture.session.torrent.info_bytes());
    try fixture.session.ack_metadata(true, 100);
    try fixture.session.ack_output(true, 100);
    try fixture.session.feed("\x00\x00\x00\x01\x01", 100);
    try fixture.session.ack_output(true, 100);
    try fixture.block(0, 0, fixture.data[0..16384]);
    try fixture.extended(0, "d1:md11:ut_metadatai8eee");
    try fixture.block(0, 16384, fixture.data[16384..32768]);
    try std.testing.expectEqual(Action.store, fixture.session.action());
    try std.testing.expectEqualSlices(u8, fixture.data[0..32768], fixture.session.stored_piece());
}

test "browser download: concatenated metadata stops exactly before catalogue ACK" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const raw = fixture.source[7 .. fixture.source_length - 1];
    try fixture.hash_hello(raw);
    try fixture.metadata_negotiate(raw.len);
    var payload: [1024]u8 = undefined;
    const data = try metadata.encode(.{ .data = .{
        .piece = 0,
        .total_size = @intCast(raw.len),
        .block = raw,
    } }, &payload);
    var bytes: [2048]u8 = undefined;
    const first = try wire.encode(.{ .extended = .{
        .id = metadata_download.local_id,
        .payload = data,
    } }, browser_metadata.permissive_layout, &bytes);
    const second = try wire.encode(
        .keepalive,
        browser_metadata.permissive_layout,
        bytes[first.len..],
    );
    try fixture.session.feed(bytes[0 .. first.len + second.len], 100);
    try std.testing.expectEqual(Action.metadata_ready, fixture.session.action());
    try std.testing.expectEqual(@as(u32, @intCast(first.len)), fixture.session.consumed_bytes);
    try fixture.session.ack_metadata(true, 100);
    try fixture.session.ack_output(true, 100);
    try fixture.session.feed(bytes[first.len..][0..second.len], 100);
    try std.testing.expectEqual(@as(u32, 4), fixture.session.consumed_bytes);
}

test "browser download: metadata reject early peer data and negative application ACK fail closed" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const raw = fixture.source[7 .. fixture.source_length - 1];
    try fixture.hash_hello(raw);
    try fixture.metadata_negotiate(raw.len);
    var payload: [128]u8 = undefined;
    const reject = try metadata.encode(.{ .reject = 0 }, &payload);
    try std.testing.expectError(error.MetadataRejected, fixture.extended(1, reject));
    var early_fixture: Fixture = undefined;
    try early_fixture.init();
    defer early_fixture.deinit();
    try early_fixture.hash_hello(raw);
    const request = "\x00\x00\x00\x0d\x06" ++
        "\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00";
    try std.testing.expectError(error.UnexpectedPeerData, early_fixture.session.feed(request, 100));
    var negative_fixture: Fixture = undefined;
    try negative_fixture.init();
    defer negative_fixture.deinit();
    try negative_fixture.hash_hello(raw);
    try negative_fixture.metadata_negotiate(raw.len);
    try negative_fixture.metadata_block(raw, 0);
    try std.testing.expectError(
        error.MetadataRejected,
        negative_fixture.session.ack_metadata(false, 100),
    );
    try std.testing.expectEqual(Action.fail, negative_fixture.session.action());
}

test "browser download: empty authenticated magnet EOF still waits for catalogue and flush ACK" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const raw = "d6:lengthi0e4:name1:a12:piece lengthi16384e6:pieces0:e";
    try fixture.hash_hello(raw);
    try fixture.metadata_negotiate(raw.len);
    try fixture.metadata_block(raw, 0);
    try fixture.session.end_input(100);
    try std.testing.expectEqual(Action.metadata_ready, fixture.session.action());
    try fixture.session.ack_metadata(true, 100);
    try std.testing.expectEqual(Action.flush, fixture.session.action());
    try std.testing.expectEqual(@as(usize, 0), fixture.session.output().len);
    try fixture.session.ack_flush(true, 100);
    try std.testing.expectEqual(Action.complete, fixture.session.action());
}

test "browser download: resume verifies existing pieces before HAVE and still requires flush" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    fixture.session = .{};
    try fixture.session.init(fixture.workspace, fixture.source[0..fixture.source_length], .{
        .peer_id = @splat(0x41),
        .now_ms = 100,
        .resume_existing = true,
    });
    try fixture.hello();
    try std.testing.expectEqual(Action.read_existing, fixture.session.action());
    try std.testing.expectEqual(@as(u64, 0), fixture.session.resume_offset());
    @memcpy(fixture.session.resume_destination(), fixture.data[0..32768]);
    try fixture.session.ack_resume(true, 102);
    const first = (try wire.decode(fixture.session.output(), fixture.session.peer.layout)).message;
    try std.testing.expect(first == .have and first.have == 0);
    try std.testing.expectEqual(@as(u64, 32768), fixture.session.resumed_bytes);
    try fixture.session.ack_output(true, 102);
    try std.testing.expectEqual(Action.read_existing, fixture.session.action());
    @memcpy(fixture.session.resume_destination(), fixture.data[32768..]);
    try fixture.session.ack_resume(true, 102);
    try fixture.session.ack_output(true, 102);
    try std.testing.expectEqual(Action.flush, fixture.session.action());
    try std.testing.expectEqual(@as(u64, 32771), fixture.session.resumed_bytes);
    try std.testing.expectEqual(fixture.session.total_bytes, fixture.session.written_bytes);
    try std.testing.expectEqual(@as(u64, 0), fixture.session.received_bytes);
    try fixture.session.ack_flush(true, 102);
    try std.testing.expectEqual(Action.complete, fixture.session.action());
}

test "browser download: missing and corrupt resume pieces request all blocks without credit" {
    for ([_]bool{ false, true }) |present| {
        var fixture: Fixture = undefined;
        try fixture.init();
        defer fixture.deinit();
        fixture.session = .{};
        try fixture.session.init(fixture.workspace, fixture.source[0..fixture.source_length], .{
            .peer_id = @splat(0x41),
            .now_ms = 100,
            .resume_existing = true,
        });
        try fixture.hello();
        @memset(fixture.session.resume_destination(), 0);
        try fixture.session.ack_resume(present, 102);
        try std.testing.expectEqual(Action.need_input, fixture.session.action());
        try std.testing.expectEqual(@as(u64, 0), fixture.session.verified_bytes);
        try std.testing.expectEqual(@as(u64, 0), fixture.session.resumed_bytes);
        var output: [16]u8 = undefined;
        const field = try wire.encode(.{ .bitfield = "\xc0" }, fixture.session.peer.layout, &output);
        try fixture.session.feed(field, 102);
        const unchoke = try wire.encode(.unchoke, fixture.session.peer.layout, &output);
        try fixture.session.feed(unchoke, 102);
        try std.testing.expectEqual(Action.output, fixture.session.action());
        try std.testing.expectEqual(@as(usize, 34), fixture.session.output().len);
        try fixture.session.ack_output(true, 102);
        try fixture.block(0, 0, fixture.data[0..16384]);
        try fixture.block(0, 16384, fixture.data[16384..32768]);
        try std.testing.expectEqual(Action.store, fixture.session.action());
        try std.testing.expectEqualSlices(u8, fixture.data[0..32768], fixture.session.stored_piece());
    }
}

test "browser download: resume cancellation preserves pending storage destination" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    fixture.session = .{};
    try fixture.session.init(fixture.workspace, fixture.source[0..fixture.source_length], .{
        .peer_id = @splat(0x41),
        .now_ms = 100,
        .resume_existing = true,
    });
    try fixture.hello();
    const borrowed = fixture.session.resume_destination();
    @memset(borrowed, 0x5a);
    try std.testing.expectError(error.InputBusy, fixture.session.feed(&.{}, 102));
    fixture.session.cancel();
    try std.testing.expect(std.mem.allEqual(u8, borrowed, 0x5a));
    try std.testing.expectError(error.Canceled, fixture.session.ack_resume(true, 103));
    try std.testing.expect(std.mem.allEqual(u8, borrowed, 0x5a));
    try std.testing.expectEqual(@as(u64, 0), fixture.session.verified_bytes);
    try std.testing.expectEqual(@as(u64, 0), fixture.session.resumed_bytes);
}

const SelectionFixture = struct {
    workspace: *Workspace,
    session: Session = .{},
    data: [65539]u8 = undefined,

    fn source(self: *SelectionFixture, output: []u8) ![]const u8 {
        for (&self.data, 0..) |*byte, index| byte.* = @intCast(index % 241);
        var writer: std.Io.Writer = .fixed(output);
        try writer.writeAll("d4:infod5:filesl");
        try writer.writeAll("d6:lengthi32768e4:pathl1:aee");
        try writer.writeAll("d6:lengthi32768e4:pathl1:bee");
        try writer.writeAll("d6:lengthi3e4:pathl1:cee");
        try writer.writeAll("e4:name1:t12:piece lengthi32768e6:pieces60:");
        const pieces = [_][]const u8{
            self.data[0..32768],
            self.data[32768..65536],
            self.data[65536..],
        };
        for (pieces) |bytes| {
            var hash: [20]u8 = undefined;
            std.crypto.hash.Sha1.hash(bytes, &hash, .{});
            try writer.writeAll(&hash);
        }
        try writer.writeAll("ee");
        return writer.buffered();
    }

    fn request_after_unchoke(self: *SelectionFixture) !wire.Request {
        try self.session.ack_output(true, 101);
        var hello: [68]u8 = undefined;
        _ = try handshake.encode_handshake(.{
            .info_hash = self.session.torrent.info_hash,
            .peer_id = @splat(0x42),
        }, &hello);
        try self.session.feed(&hello, 101);
        try self.session.ack_output(true, 101);
        var bytes: [16]u8 = undefined;
        const layout = self.session.peer.layout;
        const first = try wire.encode(.{ .bitfield = "\xe0" }, layout, &bytes);
        const second = try wire.encode(.unchoke, layout, bytes[first.len..]);
        try self.session.feed(bytes[0 .. first.len + second.len], 102);
        const message = (try wire.decode(self.session.output(), layout)).message;
        if (message != .request) return error.TestUnexpectedResult;
        return message.request;
    }
};

test "browser download: magnet so= selection fetches only pieces of selected files" {
    const fixture = try std.testing.allocator.create(SelectionFixture);
    defer std.testing.allocator.destroy(fixture);
    fixture.* = .{ .workspace = try std.testing.allocator.create(Workspace) };
    defer std.testing.allocator.destroy(fixture.workspace);
    var source_bytes: [512]u8 = undefined;
    const source = try fixture.source(&source_bytes);
    try fixture.session.init(fixture.workspace, source, .{
        .peer_id = @splat(0x41),
        .now_ms = 100,
        .files = .{ .bits = 0b100, .explicit = true, .v1_indices = true },
    });
    try std.testing.expectEqual(@as(u64, 3), fixture.session.wanted_bytes);
    try std.testing.expectEqual(@as(u64, 65539), fixture.session.total_bytes);
    const request = try fixture.request_after_unchoke();
    try std.testing.expectEqual(@as(u32, 2), request.piece_index);
    try std.testing.expectEqual(@as(u32, 3), request.length_bytes);
    try fixture.session.ack_output(true, 102);
    var frame: [32]u8 = undefined;
    const encoded = try wire.encode(.{ .piece = .{
        .piece_index = 2,
        .begin_bytes = 0,
        .block = fixture.data[65536..],
    } }, fixture.session.peer.layout, &frame);
    try fixture.session.feed(encoded, 103);
    try std.testing.expectEqual(Action.store, fixture.session.action());
    try std.testing.expectEqual(@as(u64, 65536), fixture.session.piece_offset());
    try fixture.session.end_input(103);
    try fixture.session.ack_store(true, 103);
    try std.testing.expectEqual(Action.flush, fixture.session.action());
    try fixture.session.ack_flush(true, 103);
    try std.testing.expectEqual(Action.complete, fixture.session.action());
    try std.testing.expectEqual(@as(u64, 3), fixture.session.written_bytes);
}

test "browser download: so= selections past the catalogue reject before any transfer" {
    const fixture = try std.testing.allocator.create(SelectionFixture);
    defer std.testing.allocator.destroy(fixture);
    fixture.* = .{ .workspace = try std.testing.allocator.create(Workspace) };
    defer std.testing.allocator.destroy(fixture.workspace);
    var source_bytes: [512]u8 = undefined;
    const source = try fixture.source(&source_bytes);
    try std.testing.expectError(error.InvalidFileIndex, fixture.session.init(
        fixture.workspace,
        source,
        .{ .peer_id = @splat(0x41), .now_ms = 100, .files = .{ .bits = 0b1000, .explicit = true } },
    ));
    try std.testing.expectEqual(Action.fail, fixture.session.action());
    try fixture.session.init(fixture.workspace, source, .{
        .peer_id = @splat(0x41),
        .now_ms = 100,
        .files = .{ .bits = 0b010, .explicit = true },
    });
    const request = try fixture.request_after_unchoke();
    try std.testing.expectEqual(@as(u32, 1), request.piece_index);
    try std.testing.expectEqual(@as(u64, 32768), fixture.session.wanted_bytes);
}
