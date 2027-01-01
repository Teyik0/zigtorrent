const std = @import("std");
const builtin = @import("builtin");
const testing_io = @import("../../io/testing.zig").io();
const in_place = @import("../../io/in_place.zig");
const connection_module = @import("connection.zig");
const packet = @import("packet.zig");
const address_policy = @import("address.zig");
const mux = @import("multiplexer.zig");
const peer_failure = @import("../peer_failure.zig");
const socket_mtu = @import("socket_mtu.zig");
const udp_send = @import("../udp_send.zig");
const Io = std.Io;
pub const close_linger_us_max: u32 = 1500000;
pub const abandon_reset_us_max: u32 = 5000;
pub const receive_batch_max = 8;
pub const ack_delay_us = 2000;

pub const Workspace = struct {
    connection: connection_module.Workspace,
    received: [receive_batch_max * 1501]u8,
};

pub const Options = struct {
    address: Io.net.IpAddress,
    timeout_ms: u32,
    tuning_source: ?*connection_module.TuningSource = null,
    finish_us: ?u64 = null,
    connection_finish_us: ?u64 = null,
};

fn source_generation(source: ?*connection_module.TuningSource) u32 {
    const active = source orelse return 0;
    return active.generation.load(.acquire);
}

fn source_tuning(io: Io, source: ?*connection_module.TuningSource) connection_module.Tuning {
    const active = source orelse return .{};
    return active.read(io);
}

pub const AcceptOptions = struct {
    timeout_ms: u32,
    finish_us: ?u64 = null,
    close_on_eof: bool = false,
};

pub const Stream = struct {
    io: Io,
    socket: Io.net.Socket,
    address: Io.net.IpAddress,
    finish_us: ?u64,
    connection: connection_module.Connection,
    workspace: *Workspace,
    ignored_packets: u32 = 0,
    multiplexed: ?mux.Handle = null,
    closed: bool = false,
    write_cut: bool = false,
    close_on_eof: bool = false,
    operation_finish_us: ?u64 = null,
    operation_timeout_ms: ?u32 = null,
    tuning_source: ?*connection_module.TuningSource = null,
    settings_generation: u32 = 0,

    pub fn connect(io: Io, options: Options, workspace: *Workspace) !Stream {
        if (options.timeout_ms == 0 or options.timeout_ms > 60000) return error.InvalidTimeout;
        try address_policy.validate_peer(options.address);
        const local: Io.net.IpAddress = switch (options.address) {
            .ip4 => .{ .ip4 = .{ .bytes = @splat(0), .port = 0 } },
            .ip6 => .{ .ip6 = .{ .bytes = @splat(0), .port = 0 } },
        };
        const socket = try local.bind(io, .{
            .mode = .dgram,
            .protocol = .udp,
            .ip6_only = if (local == .ip6) true else null,
        });
        errdefer socket.close(io);
        socket_mtu.widen_receive_buffer(io, &socket);
        var entropy: [4]u8 = undefined;
        io.random(&entropy);
        const now = try now_us(io);
        var initial_finish_us = now + @as(u64, options.timeout_ms) * 1000;
        if (options.finish_us) |limit_us| initial_finish_us = @min(initial_finish_us, limit_us);
        if (options.connection_finish_us) |limit_us|
            initial_finish_us = @min(initial_finish_us, limit_us);
        if (initial_finish_us <= now) return error.Timeout;
        var result = Stream{
            .io = io,
            .socket = socket,
            .address = options.address,
            .tuning_source = options.tuning_source,
            .settings_generation = source_generation(options.tuning_source),
            .finish_us = options.connection_finish_us orelse initial_finish_us,
            .operation_finish_us = initial_finish_us,
            .workspace = workspace,
            .connection = try connection_module.Connection.start_client(&workspace.connection, .{
                .connection_id = std.mem.readInt(u16, entropy[0..2], .big),
                .seq_nr = std.mem.readInt(u16, entropy[2..4], .big),
                .now_us = now,
                .enable_path_mtu = try socket_mtu.initialize(io, &socket),
                .tuning = source_tuning(io, options.tuning_source),
            }),
        };
        result.connection.ack_delay_us = ack_delay_us;
        errdefer result.reset_abandoned();
        while (result.connection.state != .connected) try result.pump_until(initial_finish_us);
        return result;
    }

    pub fn connect_multiplexer(
        io: Io,
        handle: mux.Handle,
        options: AcceptOptions,
        workspace: *Workspace,
    ) !Stream {
        const initial = try handle.owner.claim_outgoing(handle, io);
        errdefer handle.owner.release(handle, io);
        if (overlap(std.mem.asBytes(workspace), std.mem.asBytes(handle.owner)))
            return error.BufferOverlap;
        const finish_us = try execution_finish(io, options.timeout_ms);
        if (initial.direction != .outgoing) return error.InvalidUtpDirection;
        const reserved_finish_us = initial.finish_us orelse return error.InvalidUtpDirection;
        var entropy: [2]u8 = undefined;
        io.random(&entropy);
        const source = handle.owner.tuning_source;
        const generation = source_generation(source);
        const tuning = source_tuning(io, source);
        var result: Stream = .{
            .io = io,
            .socket = initial.socket,
            .address = initial.address,
            .tuning_source = source,
            .settings_generation = generation,
            .finish_us = @min(reserved_finish_us, options.finish_us orelse reserved_finish_us),
            .operation_timeout_ms = options.timeout_ms,
            .workspace = workspace,
            .multiplexed = handle,
            .close_on_eof = options.close_on_eof,
            .connection = try connection_module.Connection.start_client(
                &workspace.connection,
                .{
                    .connection_id = initial.connection_id,
                    .seq_nr = std.mem.readInt(u16, &entropy, .big),
                    .now_us = try now_us(io),
                    .enable_path_mtu = initial.path_mtu_enabled,
                    .tuning = tuning,
                },
            ),
        };
        result.connection.defer_fin_ack = options.close_on_eof;
        result.connection.ack_delay_us = ack_delay_us;
        const initial_finish_us = result.bounded_finish(finish_us);
        try check_deadline(io, initial_finish_us);
        errdefer result.reset_abandoned();
        while (result.connection.state != .connected) try result.pump_until(initial_finish_us);
        return result;
    }

    pub fn from_multiplexer(
        io: Io,
        handle: mux.Handle,
        options: AcceptOptions,
        workspace: *Workspace,
    ) !Stream {
        errdefer handle.owner.release(handle, io);
        if (overlap(std.mem.asBytes(workspace), std.mem.asBytes(handle.owner)))
            return error.BufferOverlap;
        const finish_us = try execution_finish(io, options.timeout_ms);
        const initial = try handle.owner.inspect(handle, io, &workspace.received);
        if (initial.direction != .incoming) return error.InvalidUtpDirection;
        var entropy: [2]u8 = undefined;
        io.random(&entropy);
        const source = handle.owner.tuning_source;
        const generation = source_generation(source);
        const tuning = source_tuning(io, source);
        var result: Stream = .{
            .io = io,
            .socket = initial.socket,
            .address = initial.address,
            .tuning_source = source,
            .settings_generation = generation,
            .finish_us = options.finish_us,
            .operation_timeout_ms = options.timeout_ms,
            .workspace = workspace,
            .multiplexed = handle,
            .close_on_eof = options.close_on_eof,
            .connection = try connection_module.Connection.accept(
                &workspace.connection,
                initial.data,
                .{
                    .seq_nr = std.mem.readInt(u16, &entropy, .big),
                    .now_us = try now_us(io),
                    .enable_path_mtu = initial.path_mtu_enabled,
                    .tuning = tuning,
                },
            ),
        };
        result.connection.defer_fin_ack = options.close_on_eof;
        result.connection.ack_delay_us = ack_delay_us;
        errdefer result.reset_abandoned();
        try result.flush_output_until(result.bounded_finish(finish_us));
        return result;
    }

    pub fn abandon(self: *Stream) void {
        if (self.closed) return;
        self.reset_abandoned();
        self.deinit();
    }

    pub fn deinit(self: *Stream) void {
        if (self.closed) return;
        self.closed = true;
        if (self.multiplexed) |handle| {
            handle.owner.release(handle, self.io);
        } else self.socket.close(self.io);
    }

    pub fn write_all(self: *Stream, bytes: []const u8) !void {
        return self.write_all_until(bytes, try self.default_finish());
    }

    pub fn write_all_until(self: *Stream, bytes: []const u8, operation_finish_us: u64) !void {
        if (self.closed or self.write_cut) return error.InvalidTransportState;
        const end_us = self.bounded_finish(operation_finish_us);
        var offset: usize = 0;
        errdefer if (offset != 0 and offset < bytes.len) {
            self.write_cut = true;
        };
        while (offset < bytes.len) {
            if (self.connection.output_length != 0) try self.flush_output_until(end_us);
            try self.io.checkCancel();
            const count = try self.connection.write(
                bytes[offset..],
                try self.operation_time(end_us),
            );
            offset += count;
            try self.flush_output_until(end_us);
            if (count == 0) try self.pump_until(end_us);
        }
    }

    pub fn read_some(self: *Stream, bytes: []u8, operation_finish_us: u64) !usize {
        return self.read_some_inner(bytes, operation_finish_us) catch |err| {
            if (err == error.Timeout) {
                if (self.connection.failure) |failure| {
                    if (failure == error.Timeout) return error.ConnectionTimedOut;
                }
            }
            return err;
        };
    }

    fn read_some_inner(self: *Stream, bytes: []u8, operation_finish_us: u64) !usize {
        if (self.closed) return error.InvalidTransportState;
        if (bytes.len == 0) return 0;
        const end_us = self.bounded_finish(operation_finish_us);
        while (true) {
            if (self.close_on_eof and self.connection.eof())
                try self.connection.finish(try self.operation_time(end_us));
            try self.flush_output_until(end_us);
            _ = try self.operation_time(end_us);
            const count = try self.connection.read(bytes);
            if (count != 0) return count;
            if (self.connection.eof()) return 0;
            try self.pump_until(end_us);
        }
    }

    pub fn read_all(self: *Stream, bytes: []u8) !void {
        return self.read_all_until(bytes, try self.default_finish());
    }

    pub fn read_all_until(self: *Stream, bytes: []u8, operation_finish_us: u64) !void {
        if (self.closed) return error.InvalidTransportState;
        var offset: usize = 0;
        while (offset < bytes.len) {
            const count = self.read_some(bytes[offset..], operation_finish_us) catch |err| {
                const legacy = if (err == error.ConnectionTimedOut) error.Timeout else err;
                return peer_failure.read_error(legacy, offset != 0);
            };
            if (count == 0) return if (offset == 0) error.EndOfStream else error.TruncatedFrame;
            offset += count;
        }
    }

    pub fn finish(self: *Stream) !void {
        const finish_us = if (self.multiplexed != null)
            try self.default_finish()
        else
            self.finish_us orelse try self.default_finish();
        try self.finish_until(finish_us);
        if (self.multiplexed == null and self.connection.close_confirmed()) return;
        if (self.multiplexed) |handle| {
            var bytes: [packet.header_bytes]u8 = undefined;
            const ack = try self.close_packet(.state, &bytes);
            if (try handle.owner.retire(handle, self.io, .{
                .fin_sequence = self.connection.receive_ack,
                .ack = ack,
                .finish_us = self.bounded_finish(try now_us(self.io) + close_linger_us_max),
            })) {
                self.closed = true;
                return;
            }
        }
        try self.linger();
    }

    const Unread = enum { keep, discard };

    pub fn finish_until(self: *Stream, operation_finish_us: u64) !void {
        return self.close_until(operation_finish_us, .keep);
    }

    fn close_until(self: *Stream, operation_finish_us: u64, unread: Unread) !void {
        if (self.closed) return error.InvalidTransportState;
        const end_us = self.bounded_finish(operation_finish_us);
        try self.flush_output_until(end_us);
        if (self.multiplexed == null and !self.connection.finish_requested)
            try self.drain_queued(end_us);
        try self.connection.finish(try self.operation_time(end_us));
        while (self.connection.state != .closed) {
            if (unread == .discard) self.connection.discard_received();
            try self.pump_until(end_us);
        }
        if (unread == .discard) self.connection.discard_received();
        try self.flush_output_until(end_us);
        if (!self.connection.close_confirmed()) _ = try self.repeat_close_ack(end_us);
    }

    pub fn finish_or_abort(self: *Stream, operation_finish_us: u64) !void {
        const end_us = self.bounded_finish(operation_finish_us);
        const remaining_us = end_us -| try now_us(self.io);
        const graceful_us = end_us - @min(@as(u64, 5000), remaining_us);
        self.close_until(graceful_us, .discard) catch |err| {
            self.announce_finish() catch {};
            const reset_us = (now_us(self.io) catch return err) + abandon_reset_us_max;
            self.abort_until(@max(end_us, reset_us)) catch {};
            return err;
        };
    }

    fn announce_finish(self: *Stream) !void {
        const end_us = self.bounded_finish(try now_us(self.io) + abandon_reset_us_max);
        try self.flush_output_until(end_us);
        try self.connection.finish(try self.operation_time(end_us));
        try self.flush_output_until(end_us);
    }

    pub fn abort_until(self: *Stream, operation_finish_us: u64) !void {
        if (self.closed) return error.InvalidTransportState;
        const end_us = self.bounded_finish(operation_finish_us);
        _ = try self.operation_time(end_us);
        var bytes: [packet.header_bytes]u8 = undefined;
        const reset = try self.close_packet(.reset, &bytes);
        if (self.multiplexed) |handle| {
            try handle.owner.send(handle, self.io, reset, end_us);
        } else try self.socket.sendTimeout(self.io, &self.address, reset, deadline(end_us));
    }

    fn reset_abandoned(self: *Stream) void {
        switch (self.connection.state) {
            .syn_sent => if (!self.connection.syn_transmitted()) return,
            .connected => {},
            .closing, .closed, .failed => return,
        }
        const protection = self.io.swapCancelProtection(.blocked);
        defer _ = self.io.swapCancelProtection(protection);
        const finish_us = (now_us(self.io) catch return) + abandon_reset_us_max;
        var bytes: [packet.header_bytes]u8 = undefined;
        const reset = self.close_packet(.reset, &bytes) catch return;
        if (self.multiplexed) |handle| {
            handle.owner.send(handle, self.io, reset, finish_us) catch {};
        } else {
            self.socket.sendTimeout(self.io, &self.address, reset, deadline(finish_us)) catch {};
        }
    }

    fn close_packet(self: *Stream, kind: packet.Kind, bytes: []u8) ![]const u8 {
        return packet.encode(.{
            .kind = kind,
            .connection_id = self.connection.send_id,
            .timestamp_us = @truncate(try now_us(self.io)),
            .timestamp_difference_us = self.connection.reply_delay_us,
            .window_size = 0,
            .seq_nr = self.connection.control_sequence(),
            .ack_nr = self.connection.receive_ack,
        }, bytes);
    }

    fn repeat_close_ack(self: *Stream, finish_us: u64) !bool {
        var bytes: [packet.header_bytes]u8 = undefined;
        const ack = try self.close_packet(.state, &bytes);
        for (0..2) |_| {
            _ = self.operation_time(finish_us) catch |err| switch (err) {
                error.Timeout => return false,
                else => return err,
            };
            self.send_output(ack, self.bounded_finish(finish_us)) catch |err| switch (err) {
                error.Timeout, error.ConnectionReset, error.ConnectionResetByPeer => return false,
                else => |failure| if (!udp_send.refused(failure)) return failure,
            };
        }
        return true;
    }

    fn linger(self: *Stream) !void {
        const finish_us = self.bounded_finish(try now_us(self.io) + close_linger_us_max);
        while (try now_us(self.io) < finish_us) {
            try self.io.checkCancel();
            self.pump_until(finish_us) catch |err| switch (err) {
                error.Timeout, error.ConnectionReset, error.ConnectionResetByPeer => return,
                else => return err,
            };
        }
    }

    fn bounded_finish(self: *const Stream, finish_us: u64) u64 {
        return if (self.finish_us) |limit| @min(finish_us, limit) else finish_us;
    }

    pub fn default_finish(self: *Stream) !u64 {
        if (self.operation_finish_us) |finish_us| return self.bounded_finish(finish_us);
        if (self.operation_timeout_ms) |timeout_ms| {
            return self.bounded_finish(try execution_finish(self.io, timeout_ms));
        }
        return self.finish_us orelse error.InvalidTimeout;
    }

    pub fn timeout_deadline(self: *Stream, timeout: Io.Timeout) !u64 {
        const nanos = (try timeout_finish_ns(self.io, timeout)) orelse
            return self.default_finish();
        const micros = @divTrunc(nanos, 1000);
        if (micros < 0) return error.Timeout;
        if (micros > std.math.maxInt(u64)) return error.TimerOverflow;
        return self.bounded_finish(@intCast(micros));
    }

    fn time(self: *Stream) !u64 {
        if (self.closed) return error.InvalidTransportState;
        if (self.multiplexed) |handle| try handle.owner.check_peer(handle, self.io);
        const now = try now_us(self.io);
        if (self.finish_us) |finish_us| {
            if (now >= finish_us) return error.Timeout;
        }
        return now;
    }

    fn operation_time(self: *Stream, finish_us: u64) !u64 {
        const now = try self.time();
        if (now >= finish_us) return error.Timeout;
        return now;
    }

    fn flush_output(self: *Stream) !void {
        return self.flush_output_until(try self.default_finish());
    }

    fn flush_output_until(self: *Stream, finish_us: u64) !void {
        for (0..64) |_| {
            try self.io.checkCancel();
            const now = try self.time();
            if (now >= finish_us) return error.Timeout;
            const bytes = (try self.connection.poll(now)) orelse return;
            self.send_output(bytes, finish_us) catch |err| {
                if (err == error.MessageOversize and
                    try self.connection.reject_path_probe(try self.time())) continue;
                if (err == error.PathMtuRestoreFailed) self.deinit();
                if (udp_send.refused(err) or try self.multiplexed_send_dropped(err, finish_us)) {
                    try self.connection.sent(try self.time());
                    return;
                }
                return err;
            };
            try self.connection.sent(try self.time());
        }
    }

    fn multiplexed_send_dropped(self: *Stream, err: anyerror, finish_us: u64) !bool {
        if (err != error.Timeout or self.multiplexed == null) return false;
        return try now_us(self.io) < self.bounded_finish(finish_us);
    }

    fn send_output(self: *Stream, bytes: []const u8, finish_us: u64) !void {
        const probe = self.connection.output_path_probe();
        if (self.multiplexed) |handle| {
            if (probe) return handle.owner.send_probe(
                handle,
                self.io,
                bytes,
                self.bounded_finish(finish_us),
            );
            return handle.owner.send(handle, self.io, bytes, self.bounded_finish(finish_us));
        }
        try socket_mtu.send(self.io, &self.socket, .{
            .destination = &self.address,
            .bytes = bytes,
            .timeout = deadline(self.bounded_finish(finish_us)),
            .probe = probe,
        });
    }

    fn refresh_settings(self: *Stream) !void {
        const source = self.tuning_source orelse return;
        const generation = source.generation.load(.acquire);
        if (generation == self.settings_generation) return;
        self.settings_generation = generation;
        try self.connection.retune(source.read(self.io));
    }

    fn pump_until(self: *Stream, finish_us: u64) !void {
        try self.refresh_settings();
        try self.flush_output_until(finish_us);
        const now = try self.time();
        const wake_us = try self.connection.wait_deadline(
            now,
            self.bounded_finish(finish_us),
        );
        if (self.multiplexed) |handle| {
            const received = handle.owner.receive(
                handle,
                self.io,
                &self.workspace.received,
                wake_us,
            ) catch |err| switch (err) {
                error.Timeout => return,
                else => return err,
            };
            try self.ingest_datagram(received);
            try self.ingest_queued(handle);
        } else _ = try self.receive_batch(wake_us);
        try self.flush_output_until(finish_us);
    }

    fn ingest_queued(self: *Stream, handle: mux.Handle) !void {
        for (1..receive_batch_max) |_| {
            const received = try handle.owner.receive_queued(
                handle,
                self.io,
                &self.workspace.received,
            ) orelse return;
            try self.ingest_datagram(received);
        }
    }

    fn ingest_datagram(self: *Stream, received: []const u8) !void {
        const decoded = packet.decode(received) catch return self.ignore_packet();
        if (decoded.kind == .syn) {
            if (decoded.connection_id != self.connection.send_id or
                self.connection.received_syn != decoded.seq_nr) return self.ignore_packet();
        } else if (decoded.connection_id != self.connection.receive_id) {
            return self.ignore_packet();
        }
        try self.connection.ingest(received, try self.time());
    }

    fn drain_queued(self: *Stream, finish_us: u64) !void {
        var batches: u32 = 0;
        while (batches < receive_batch_max) : (batches += 1) {
            const wake_us = try self.operation_time(finish_us);
            if (try self.receive_batch(wake_us) == 0) return;
        }
    }

    fn receive_batch(self: *Stream, wake_us: u64) !usize {
        var messages: [receive_batch_max]Io.net.IncomingMessage = @splat(.init);
        const failure, const count = self.socket.receiveManyTimeout(
            self.io,
            &messages,
            &self.workspace.received,
            .{},
            deadline(wake_us),
        );
        if (failure) |err| switch (err) {
            error.Timeout => return 0,
            else => return err,
        };
        for (messages[0..count]) |message| {
            if (!address_policy.source_valid(message.from) or
                !message.from.eql(&self.address) or message.flags.trunc or
                message.data.len > 1500)
            {
                try self.ignore_packet();
                continue;
            }
            try self.ingest_datagram(message.data);
        }
        return count;
    }

    fn ignore_packet(self: *Stream) !void {
        self.ignored_packets += 1;
        if (self.ignored_packets > 1024) return error.TooManyPackets;
    }
};

pub const Listener = struct {
    io: Io,
    socket: ?Io.net.Socket,
    address: Io.net.IpAddress,
    finish_us: u64,
    path_mtu_enabled: bool = false,

    pub fn init(io: Io, options: Options) !Listener {
        var finish = try execution_finish(io, options.timeout_ms);
        if (options.finish_us) |limit| finish = @min(finish, limit);
        try address_policy.validate_listen(options.address);
        const socket = try options.address.bind(io, .{
            .mode = .dgram,
            .protocol = .udp,
            .ip6_only = if (options.address == .ip6) true else null,
        });
        errdefer socket.close(io);
        return .{
            .io = io,
            .socket = socket,
            .address = socket.address,
            .finish_us = finish,
            .path_mtu_enabled = try socket_mtu.initialize(io, &socket),
        };
    }

    pub fn deinit(self: *Listener) void {
        if (self.socket) |socket| socket.close(self.io);
        self.socket = null;
    }

    pub fn accept(self: *Listener, workspace: *Workspace) !Stream {
        const socket = self.socket orelse return error.InvalidTransportState;
        for (0..1024) |_| {
            try check_deadline(self.io, self.finish_us);
            const received = try socket.receiveTimeout(
                self.io,
                &workspace.received,
                deadline(self.finish_us),
            );
            if (!address_policy.same_family(received.from, self.address) or
                !address_policy.source_valid(received.from) or received.flags.trunc) continue;
            const decoded = packet.decode(received.data) catch continue;
            if (decoded.kind != .syn) continue;
            var entropy: [2]u8 = undefined;
            self.io.random(&entropy);
            var stream = Stream{
                .io = self.io,
                .socket = socket,
                .address = received.from,
                .finish_us = self.finish_us,
                .workspace = workspace,
                .connection = try connection_module.Connection.accept(
                    &workspace.connection,
                    received.data,
                    .{
                        .seq_nr = std.mem.readInt(u16, &entropy, .big),
                        .now_us = try now_us(self.io),
                        .enable_path_mtu = self.path_mtu_enabled,
                    },
                ),
            };
            stream.connection.ack_delay_us = ack_delay_us;
            try stream.flush_output();
            self.socket = null;
            return stream;
        }
        return error.TooManyPackets;
    }
};

pub fn execution_finish(io: Io, timeout_ms: u32) !u64 {
    if (timeout_ms == 0 or timeout_ms > 60000) return error.InvalidTimeout;
    return try now_us(io) + @as(u64, timeout_ms) * 1000;
}

pub fn check_deadline(io: Io, finish_us: u64) !void {
    if (try now_us(io) >= finish_us) return error.Timeout;
}

fn deadline(time_us: u64) Io.Timeout {
    return .{ .deadline = .{
        .clock = .awake,
        .raw = .fromNanoseconds(@as(i96, time_us) * 1000),
    } };
}

fn now_us(io: Io) !u64 {
    const value = @divTrunc(Io.Clock.awake.now(io).nanoseconds, 1000);
    if (value < 0 or value > std.math.maxInt(u64) - 60000000) return error.TimerOverflow;
    return @intCast(value);
}

test "uTP stream: reject invalid options before network access" {
    try std.testing.expect(@sizeOf(Stream) + @sizeOf(Workspace) <= 6 * 1024 * 1024);
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(1) };
    try std.testing.expectError(error.InvalidTimeout, Stream.connect(testing_io, .{
        .address = address,
        .timeout_ms = 0,
    }, workspace));
    try std.testing.expectError(error.InvalidTimeout, Stream.connect(testing_io, .{
        .address = address,
        .timeout_ms = 60001,
    }, workspace));
    try std.testing.expectError(error.InvalidPort, Stream.connect(testing_io, .{
        .address = .{ .ip4 = .loopback(0) },
        .timeout_ms = 1,
    }, workspace));
}

const TestLinger = struct {
    stream: *Stream,
    entered: std.atomic.Value(bool) = .init(false),

    fn run(self: *TestLinger) !void {
        self.entered.store(true, .release);
        try self.stream.linger();
    }
};

fn test_closed_stream(io: Io, workspace: *Workspace, address: Io.net.IpAddress) !Stream {
    var bytes: [20]u8 = undefined;
    const start_us = try now_us(io);
    const syn = try packet.encode(.{
        .kind = .syn,
        .connection_id = 1,
        .timestamp_us = @truncate(start_us),
        .timestamp_difference_us = 0,
        .window_size = 65536,
        .seq_nr = 1,
        .ack_nr = 0,
    }, &bytes);
    var connection = try connection_module.Connection.accept(&workspace.connection, syn, .{
        .seq_nr = 2,
        .now_us = start_us,
    });
    connection.state = .closed;
    connection.remote_fin = true;
    connection.fin_acknowledged = true;
    connection.finish_requested = true;
    connection.fin_queued = true;
    connection.ack_due = false;
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const finish_us = try execution_finish(io, 6000);
    return .{
        .io = io,
        .socket = try local.bind(io, .{ .mode = .dgram, .protocol = .udp }),
        .address = address,
        .finish_us = finish_us,
        .workspace = workspace,
        .connection = connection,
    };
}

test "uTP stream: close control packets retain the terminal FIN sequence" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var stream = try test_closed_stream(io, workspace, .{ .ip4 = .loopback(1) });
    defer stream.deinit();
    stream.connection.synack_sequence = null;
    stream.connection.send_next = 0;
    var bytes: [packet.header_bytes]u8 = undefined;
    for ([_]packet.Kind{ .state, .reset }) |kind| {
        const control = try packet.decode(try stream.close_packet(kind, &bytes));
        try std.testing.expectEqual(kind, control.kind);
        try std.testing.expectEqual(@as(u16, 65535), control.seq_nr);
        try std.testing.expectEqual(stream.connection.receive_ack, control.ack_nr);
    }
}

test "uTP stream: queued writes piggyback ACK unless an immutable STATE is already prepared" {
    const io = testing_io;
    for ([_]bool{ false, true }) |prepared| {
        const workspace = try std.testing.allocator.create(Workspace);
        defer std.testing.allocator.destroy(workspace);
        const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        const peer = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
        defer peer.close(io);
        var stream = try test_closed_stream(io, workspace, peer.address);
        defer stream.deinit();
        stream.connection.state = .connected;
        stream.connection.remote_fin = false;
        stream.connection.fin_acknowledged = false;
        stream.connection.finish_requested = false;
        stream.connection.fin_queued = false;
        var encoded: [1500]u8 = undefined;
        const request = try packet.encode(.{
            .kind = .data,
            .connection_id = stream.connection.receive_id,
            .timestamp_us = 1,
            .timestamp_difference_us = 0,
            .window_size = 65536,
            .seq_nr = 2,
            .ack_nr = 1,
            .payload = "request",
        }, &encoded);
        const now = try now_us(io);
        try stream.connection.ingest(request, now);
        if (prepared) _ = try stream.connection.poll(now);
        try stream.write_all_until("reply", stream.finish_us.?);
        const timeout = deadline(stream.finish_us.?);
        var received = try peer.receiveTimeout(io, &encoded, timeout);
        if (prepared) {
            const ack = try packet.decode(received.data);
            try std.testing.expectEqual(packet.Kind.state, ack.kind);
            try std.testing.expectEqual(@as(u16, 2), ack.ack_nr);
            received = try peer.receiveTimeout(io, &encoded, timeout);
        }
        const reply = try packet.decode(received.data);
        try std.testing.expectEqual(packet.Kind.data, reply.kind);
        try std.testing.expectEqual(@as(u16, 2), reply.ack_nr);
        try std.testing.expectEqualStrings("reply", reply.payload);
        try std.testing.expectError(error.Timeout, peer.receiveTimeout(
            io,
            &encoded,
            deadline(try now_us(io) + 10000),
        ));
    }
}

test "uTP stream: bounded socket receive batches retain exact bytes and cumulative ACKs" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const peer = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer peer.close(io);
    var stream = try test_closed_stream(io, workspace, peer.address);
    defer stream.deinit();
    stream.connection.state = .connected;
    stream.connection.remote_fin = false;
    stream.connection.fin_acknowledged = false;
    stream.connection.finish_requested = false;
    stream.connection.fin_queued = false;
    var payload: [1200]u8 = undefined;
    var encoded: [1500]u8 = undefined;
    for (0..9) |index| {
        @memset(&payload, @intCast(index));
        const bytes = try packet.encode(.{
            .kind = .data,
            .connection_id = stream.connection.receive_id,
            .timestamp_us = 1,
            .timestamp_difference_us = 0,
            .window_size = 65536,
            .seq_nr = @intCast(2 + index),
            .ack_nr = 1,
            .payload = &payload,
        }, &encoded);
        try peer.sendTimeout(io, &stream.socket.address, bytes, deadline(stream.finish_us.?));
    }
    var output: [8 * payload.len]u8 = undefined;
    var received: usize = 0;
    for (0..9) |_| {
        try stream.pump_until(stream.finish_us.?);
        const count = stream.connection.read_length;
        try std.testing.expect(count != 0 and count <= output.len);
        const response = try peer.receiveTimeout(io, &encoded, deadline(stream.finish_us.?));
        const ack = try packet.decode(response.data);
        try std.testing.expectEqual(packet.Kind.state, ack.kind);
        try std.testing.expectEqual(@as(u16, @intCast(1 + (received + count) / 1200)), ack.ack_nr);
        try std.testing.expectEqual(count, try stream.connection.read(&output));
        for (output[0..count], received..) |byte, index| {
            try std.testing.expectEqual(@as(u8, @intCast(index / 1200)), byte);
        }
        received += count;
        if (received == 9 * payload.len) break;
    }
    try std.testing.expectEqual(@as(usize, 9 * payload.len), received);
    try std.testing.expectError(error.Timeout, peer.receiveTimeout(
        io,
        &encoded,
        deadline(try now_us(io) + 10000),
    ));
}

test "uTP stream: a read deadline that expires after a batch arrives keeps its datagrams" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const peer = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer peer.close(io);
    var stream = try test_closed_stream(io, workspace, peer.address);
    defer stream.deinit();
    stream.connection.state = .connected;
    stream.connection.remote_fin = false;
    stream.connection.fin_acknowledged = false;
    stream.connection.finish_requested = false;
    stream.connection.fin_queued = false;
    const payload: [1200]u8 = @splat(7);
    var encoded: [1500]u8 = undefined;
    var output: [payload.len * receive_batch_max]u8 = undefined;
    var received_bytes: usize = 0;
    for (0..256) |index| {
        try peer.sendTimeout(io, &stream.socket.address, try packet.encode(.{
            .kind = .data,
            .connection_id = stream.connection.receive_id,
            .timestamp_us = 1,
            .timestamp_difference_us = 0,
            .window_size = 65536,
            .seq_nr = @intCast(2 + index),
            .ack_nr = 1,
            .payload = &payload,
        }, &encoded), deadline(stream.finish_us.?));
        const finish_us = try now_us(io) + index % 32;
        received_bytes += stream.read_some(&output, finish_us) catch |err| expired: {
            if (err != error.Timeout) return err;
            break :expired 0;
        };
        if (index % receive_batch_max != receive_batch_max - 1) continue;
        while (received_bytes < (index + 1) * payload.len) {
            const count = try stream.read_some(&output, stream.finish_us.?);
            try std.testing.expect(count != 0);
            received_bytes += count;
        }
    }
    try std.testing.expectEqual(256 * payload.len, received_bytes);
}

test "uTP stream: hostile datagrams inside a receive batch retain the following valid data" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const peer = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer peer.close(io);
    const stranger = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer stranger.close(io);
    var stream = try test_closed_stream(io, workspace, peer.address);
    defer stream.deinit();
    stream.connection.state = .connected;
    stream.connection.remote_fin = false;
    stream.connection.fin_acknowledged = false;
    stream.connection.finish_requested = false;
    stream.connection.fin_queued = false;
    var encoded: [1500]u8 = undefined;
    const bytes = try packet.encode(.{
        .kind = .data,
        .connection_id = stream.connection.receive_id,
        .timestamp_us = 1,
        .timestamp_difference_us = 0,
        .window_size = 65536,
        .seq_nr = 2,
        .ack_nr = 1,
        .payload = "ok",
    }, &encoded);
    const timeout = deadline(stream.finish_us.?);
    try stranger.sendTimeout(io, &stream.socket.address, bytes, timeout);
    try peer.sendTimeout(io, &stream.socket.address, "bad", timeout);
    encoded[3] +%= 1;
    try peer.sendTimeout(io, &stream.socket.address, bytes, timeout);
    encoded[3] -%= 1;
    const oversized: [1600]u8 = @splat(0);
    try peer.sendTimeout(io, &stream.socket.address, &oversized, timeout);
    try peer.sendTimeout(io, &stream.socket.address, bytes, timeout);
    for (0..5) |_| {
        try stream.pump_until(stream.finish_us.?);
        if (stream.ignored_packets == 4 and stream.connection.read_length == 2) break;
    }
    try std.testing.expectEqual(@as(u32, 4), stream.ignored_packets);
    var output: [2]u8 = undefined;
    try std.testing.expectEqual(output.len, try stream.connection.read(&output));
    try std.testing.expectEqualStrings("ok", &output);
    const response = try peer.receiveTimeout(io, &encoded, timeout);
    try std.testing.expectEqual(@as(u16, 2), (try packet.decode(response.data)).ack_nr);
}

test "uTP stream: cancellation interrupts the post close grace without its full delay" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const peer = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer peer.close(io);
    var stream = try test_closed_stream(io, workspace, peer.address);
    defer stream.deinit();
    var task: TestLinger = .{ .stream = &stream };
    var future = try io.concurrent(TestLinger.run, .{&task});
    defer _ = future.cancel(io) catch {};
    const entered_finish_us = try now_us(io) + 500000;
    while (!task.entered.load(.acquire)) {
        if (try now_us(io) >= entered_finish_us) return error.TestStartTimeout;
        try Io.sleep(io, .fromMilliseconds(1), .awake);
    }
    try Io.sleep(io, .fromMilliseconds(10), .awake);
    const before_us = try now_us(io);
    try std.testing.expectError(error.Canceled, future.cancel(io));
    try std.testing.expect(try now_us(io) - before_us < 500000);
}

test "uTP stream: the completed connection grace never extends its global deadline" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const peer = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer peer.close(io);
    var stream = try test_closed_stream(io, workspace, peer.address);
    defer stream.deinit();
    const before_us = try now_us(io);
    stream.finish_us = before_us + 100000;
    try stream.linger();
    const elapsed_us = try now_us(io) - before_us;
    try std.testing.expect(elapsed_us >= 75000 and elapsed_us < 750000);
}

fn overlap(first: []const u8, second: []const u8) bool {
    const a = @intFromPtr(first.ptr);
    const b = @intFromPtr(second.ptr);
    return if (a <= b) b - a < first.len else a - b < second.len;
}

pub fn timeout_finish_ns(io: Io, timeout: Io.Timeout) !?i96 {
    switch (timeout) {
        .none => return null,
        .deadline => |value| if (value.clock == .awake) return value.raw.nanoseconds,
        .duration => {},
    }
    const now = Io.Clock.awake.now(io).nanoseconds;
    if (now < 0) return error.TimerOverflow;
    const remaining = switch (timeout) {
        .none => return null,
        .duration => |value| value.raw.nanoseconds,
        .deadline => |value| blk: {
            if (value.clock == .awake) return value.raw.nanoseconds;
            break :blk std.math.sub(
                i96,
                value.raw.nanoseconds,
                value.clock.now(io).nanoseconds,
            ) catch return error.TimerOverflow;
        },
    };
    if (remaining <= 0) return now;
    return std.math.add(i96, now, remaining) catch return error.TimerOverflow;
}

pub fn timeout_finish_us(io: Io, timeout: Io.Timeout, hard_finish_us: u64) !u64 {
    const nanos = (try timeout_finish_ns(io, timeout)) orelse return hard_finish_us;
    if (nanos <= 0) return 0;
    const micros = @divFloor(nanos, 1000);
    if (micros > std.math.maxInt(u64)) return error.TimerOverflow;
    return @min(@as(u64, @intCast(micros)), hard_finish_us);
}

const TestReadable = struct {
    listener: *Listener,
    workspace: *Workspace,
    next: Io.Event = .unset,
    release: Io.Event = .unset,

    fn run(self: *TestReadable, io: Io) !void {
        var stream = try self.listener.accept(self.workspace);
        defer stream.deinit();
        try stream.write_all("abc");
        try self.next.wait(io);
        try stream.write_all("def");
        try self.release.wait(io);
    }
};

test "uTP stream: partial reads retain prepared ACK across operation timeout and renewed deadline" {
    const io = testing_io;
    const server_workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(server_workspace);
    const client_workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(client_workspace);
    var listener = try Listener.init(io, .{
        .address = .{ .ip4 = .loopback(0) },
        .timeout_ms = 3000,
    });
    defer listener.deinit();
    var server: TestReadable = .{ .listener = &listener, .workspace = server_workspace };
    var task = try io.concurrent(TestReadable.run, .{ &server, io });
    defer _ = task.cancel(io) catch {};
    const global_finish_us = try now_us(io) + 2000000;
    var stream = try Stream.connect(io, .{
        .address = listener.address,
        .timeout_ms = 1000,
        .finish_us = try now_us(io) + 500000,
        .connection_finish_us = global_finish_us,
    }, client_workspace);
    defer stream.deinit();
    try std.testing.expectEqual(global_finish_us, stream.finish_us);
    var output: [8]u8 = undefined;
    const first = try stream.read_some(&output, try now_us(io) + 500000);
    try std.testing.expectEqual(@as(usize, 3), first);
    try std.testing.expectEqualStrings("abc", output[0..first]);
    stream.connection.ack_due = true;
    try std.testing.expectEqual(@as(u16, 0), stream.connection.output_length);
    const prepared = (try stream.connection.poll(try now_us(io))) orelse
        return error.TestAckMissing;
    try std.testing.expectEqual(packet.Kind.state, (try packet.decode(prepared)).kind);
    var saved: [packet.packet_bytes_max]u8 = undefined;
    @memcpy(saved[0..prepared.len], prepared);
    try std.testing.expectError(error.Timeout, stream.read_some(&output, try now_us(io) - 1));
    try std.testing.expectEqualSlices(
        u8,
        saved[0..prepared.len],
        stream.workspace.connection.datagram[0..stream.connection.output_length],
    );
    try std.testing.expect(stream.connection.failure == null);
    try io.sleep(.fromMilliseconds(550), .awake);
    try std.testing.expectError(error.Timeout, stream.read_all(output[0..1]));
    server.next.set(io);
    const second = try stream.read_some(&output, try now_us(io) + 500000);
    try std.testing.expectEqual(@as(usize, 3), second);
    try std.testing.expectEqualStrings("def", output[0..second]);
    server.release.set(io);
    try task.await(io);
}

test "uTP stream: partial data EOF and truncation never consume bytes after hard deadline" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const peer = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer peer.close(io);
    var stream = try test_closed_stream(io, workspace, peer.address);
    defer stream.deinit();
    @memcpy(workspace.connection.application[0..3], "abc");
    stream.connection.read_length = 3;
    var output: [8]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 3), try stream.read_some(&output, stream.finish_us.?));
    try std.testing.expectEqualStrings("abc", output[0..3]);
    try std.testing.expectEqual(@as(usize, 0), try stream.read_some(&output, stream.finish_us.?));
    @memcpy(workspace.connection.application[0..2], "de");
    stream.connection.read_length = 2;
    try std.testing.expectError(error.TruncatedFrame, stream.read_all(&output));
    try std.testing.expectEqualStrings("de", output[0..2]);
    @memcpy(workspace.connection.application[0..3], "fgh");
    stream.connection.read_length = 3;
    stream.finish_us = try now_us(io) - 1;
    try std.testing.expectError(error.Timeout, stream.read_some(&output, std.math.maxInt(u64)));
    try std.testing.expectEqual(@as(u32, 3), stream.connection.read_length);
}

test "uTP stream: terminal retransmission failure differs from recoverable operation timeout" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const peer = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer peer.close(io);
    var stream = try test_closed_stream(io, workspace, peer.address);
    defer stream.deinit();
    stream.connection.failure = error.Timeout;
    stream.connection.state = .failed;
    var output: [1]u8 = undefined;
    try std.testing.expectError(
        error.ConnectionTimedOut,
        stream.read_some(&output, stream.finish_us.?),
    );
    try std.testing.expectError(error.Timeout, stream.read_all(&output));
    try std.testing.expect(stream.connection.failure != null);
}

const TestPartialWait = struct {
    stream: *Stream,
    entered: std.atomic.Value(bool) = .init(false),

    fn run(self: *TestPartialWait) !void {
        self.entered.store(true, .release);
        var output: [8]u8 = undefined;
        _ = try self.stream.read_some(&output, self.stream.finish_us.?);
    }
};

test "uTP stream: partial wait honors cancellation without resetting connection" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const peer = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer peer.close(io);
    var stream = try test_closed_stream(io, workspace, peer.address);
    defer stream.deinit();
    stream.connection.state = .connected;
    stream.connection.remote_fin = false;
    var waiter: TestPartialWait = .{ .stream = &stream };
    var task = try io.concurrent(TestPartialWait.run, .{&waiter});
    defer _ = task.cancel(io) catch {};
    for (0..500) |_| {
        if (waiter.entered.load(.acquire)) break;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    try std.testing.expect(waiter.entered.load(.acquire));
    try io.sleep(.fromMilliseconds(10), .awake);
    try std.testing.expectError(error.Canceled, task.cancel(io));
    try std.testing.expect(stream.connection.failure == null);
    try std.testing.expect(!stream.closed);
}

test "uTP stream: timeout conversion is checked and preserves finite awake caps" {
    const io = testing_io;
    const current_us = try now_us(io);
    const finish_us = current_us + 1000000;
    try std.testing.expectEqual(finish_us, try timeout_finish_us(io, .none, finish_us));
    const exact = deadline(current_us + 500000);
    try std.testing.expectEqual(current_us + 500000, try timeout_finish_us(io, exact, finish_us));
    const duration: Io.Timeout = .{ .duration = .{
        .clock = .awake,
        .raw = .fromMilliseconds(10),
    } };
    const soon = try timeout_finish_us(io, duration, finish_us);
    try std.testing.expect(soon >= current_us and soon < finish_us);
    const real: Io.Timeout = .{ .deadline = .{
        .clock = .real,
        .raw = .fromNanoseconds(Io.Clock.real.now(io).nanoseconds + 50000000),
    } };
    const converted = try timeout_finish_us(io, real, finish_us);
    try std.testing.expect(converted >= current_us and converted <= current_us + 100000);
    const overflow: Io.Timeout = .{ .duration = .{
        .clock = .awake,
        .raw = .fromNanoseconds(std.math.maxInt(i96)),
    } };
    try std.testing.expectError(error.TimerOverflow, timeout_finish_us(io, overflow, finish_us));
}

test "uTP stream: incomplete FIN abort uses remote identity within cleanup budget" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const peer = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer peer.close(io);
    var stream = try test_closed_stream(io, workspace, peer.address);
    defer stream.deinit();
    stream.connection.state = .connected;
    stream.connection.remote_fin = false;
    stream.connection.fin_acknowledged = false;
    stream.connection.finish_requested = false;
    stream.connection.fin_queued = false;
    const started_us = try now_us(io);
    try std.testing.expectError(error.Timeout, stream.finish_or_abort(started_us + 25000));
    const finished_us = try now_us(io);
    try std.testing.expect(try now_us(io) - started_us < 100000);
    var output: [1501]u8 = undefined;
    var reset_seen = false;
    for (0..4) |_| {
        const received = peer.receiveTimeout(
            io,
            &output,
            deadline(started_us + 100000),
        ) catch break;
        const decoded = try packet.decode(received.data);
        if (decoded.kind != .reset) continue;
        try std.testing.expectEqual(stream.connection.send_id, decoded.connection_id);
        try std.testing.expectEqual(stream.connection.receive_ack, decoded.ack_nr);
        reset_seen = true;
        break;
    }
    if (!reset_seen) std.debug.print("reset missing: cleanup elapsed_us={d}, budget_us=25000\n", .{
        finished_us - started_us,
    });
    try std.testing.expect(reset_seen);
}

test "uTP stream: a close whose time is already spent sends its FIN before the RESET" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const peer = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer peer.close(io);
    var stream = try test_closed_stream(io, workspace, peer.address);
    defer stream.deinit();
    stream.connection.state = .connected;
    stream.connection.remote_fin = false;
    stream.connection.fin_acknowledged = false;
    stream.connection.finish_requested = false;
    stream.connection.fin_queued = false;
    const spent_us = try now_us(io) - 1;
    try std.testing.expectError(error.Timeout, stream.finish_or_abort(spent_us));
    var output: [64]u8 = undefined;
    for ([_]packet.Kind{ .fin, .reset }) |kind| {
        const received = try peer.receiveTimeout(io, &output, deadline(try now_us(io) + 100000));
        const decoded = try packet.decode(received.data);
        try std.testing.expectEqual(kind, decoded.kind);
        try std.testing.expectEqual(stream.connection.receive_ack, decoded.ack_nr);
    }
}

test "uTP stream: a final close acknowledges late data without storing it" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const peer = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer peer.close(io);
    var stream = try test_closed_stream(io, workspace, peer.address);
    defer stream.deinit();
    stream.connection.state = .connected;
    stream.connection.remote_fin = false;
    stream.connection.fin_acknowledged = false;
    stream.connection.finish_requested = false;
    stream.connection.fin_queued = false;
    const first_sequence = stream.connection.receive_ack +% 1;
    const finish_us = try now_us(io) + 1000000;
    const payload: [1000]u8 = @splat(0x4b);
    var bytes: [1500]u8 = undefined;
    for (0..4) |index| try peer.sendTimeout(io, &stream.socket.address, try packet.encode(.{
        .kind = .data,
        .connection_id = stream.connection.receive_id,
        .seq_nr = first_sequence +% @as(u16, @intCast(index)),
        .ack_nr = stream.connection.send_base -% 1,
        .timestamp_us = 0,
        .timestamp_difference_us = 0,
        .window_size = 65536,
        .payload = &payload,
    }, &bytes), deadline(finish_us));
    const close_us = try now_us(io) + 100000;
    try std.testing.expectError(error.Timeout, stream.finish_or_abort(close_us));
    try std.testing.expectEqual(first_sequence +% 3, stream.connection.receive_ack);
    try std.testing.expectEqual(@as(u32, 0), stream.connection.read_length);
}

test "uTP stream: completed FIN never emits RESET and expired abort never sends" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const peer = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer peer.close(io);
    var stream = try test_closed_stream(io, workspace, peer.address);
    defer stream.deinit();
    try stream.finish_or_abort(try now_us(io) + 25000);
    var output: [64]u8 = undefined;
    for (0..4) |_| {
        const received = peer.receiveTimeout(
            io,
            &output,
            deadline(try now_us(io) + 5000),
        ) catch |err| switch (err) {
            error.Timeout => break,
            else => return err,
        };
        const decoded = try packet.decode(received.data);
        try std.testing.expectEqual(packet.Kind.state, decoded.kind);
        try std.testing.expectEqual(stream.connection.send_id, decoded.connection_id);
        try std.testing.expectEqual(stream.connection.receive_ack, decoded.ack_nr);
    }
    try std.testing.expectError(error.Timeout, stream.abort_until(try now_us(io) - 1));
    try std.testing.expectError(error.Timeout, peer.receiveTimeout(
        io,
        &output,
        deadline(try now_us(io) + 5000),
    ));
}

test "uTP stream: abandoned connected stream notifies the peer with RESET" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const peer = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer peer.close(io);
    var stream = try test_closed_stream(io, workspace, peer.address);
    stream.connection.state = .connected;
    const send_id = stream.connection.send_id;
    const receive_ack = stream.connection.receive_ack;
    stream.abandon();
    var output: [64]u8 = undefined;
    const received = try peer.receiveTimeout(io, &output, deadline(try now_us(io) + 100000));
    const decoded = try packet.decode(received.data);
    try std.testing.expectEqual(packet.Kind.reset, decoded.kind);
    try std.testing.expectEqual(send_id, decoded.connection_id);
    try std.testing.expectEqual(receive_ack, decoded.ack_nr);
}

test "uTP stream: abandoning an unsent SYN never sends RESET" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const peer = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer peer.close(io);
    var stream = try test_closed_stream(io, workspace, peer.address);
    stream.connection.state = .syn_sent;
    const slot = stream.connection.send_base % connection_module.send_slots_max;
    workspace.connection.outgoing[slot].kind = .syn;
    workspace.connection.outgoing[slot].transmissions = 0;
    try std.testing.expect(!stream.connection.syn_transmitted());
    stream.abandon();
    var output: [64]u8 = undefined;
    try std.testing.expectError(error.Timeout, peer.receiveTimeout(
        io,
        &output,
        deadline(try now_us(io) + 5000),
    ));
}

test "uTP stream: abandoning a closed stream never sends RESET" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const peer = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer peer.close(io);
    var stream = try test_closed_stream(io, workspace, peer.address);
    try std.testing.expectEqual(connection_module.State.closed, stream.connection.state);
    stream.abandon();
    var output: [64]u8 = undefined;
    try std.testing.expectError(error.Timeout, peer.receiveTimeout(
        io,
        &output,
        deadline(try now_us(io) + 5000),
    ));
}

test "uTP stream: RESET never mutates the prepared reliable datagram" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const peer = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer peer.close(io);
    var stream = try test_closed_stream(io, workspace, peer.address);
    defer stream.deinit();
    stream.connection.ack_due = true;
    const pending = (try stream.connection.poll(try now_us(io))) orelse
        return error.TestAckMissing;
    var saved: [packet.packet_bytes_max]u8 = undefined;
    @memcpy(saved[0..pending.len], pending);
    try stream.abort_until(try now_us(io) + 25000);
    try std.testing.expectEqual(pending.len, stream.connection.output_length);
    try std.testing.expectEqualSlices(u8, saved[0..pending.len], pending);
    var output: [64]u8 = undefined;
    const received = try peer.receiveTimeout(io, &output, deadline(try now_us(io) + 25000));
    try std.testing.expectEqual(packet.Kind.reset, (try packet.decode(received.data)).kind);
}

const PersistentTest = struct {
    const Runtime = @import("../../io/runtime.zig").Runtime;
    runtime: *Runtime,
    multiplexer: *mux.Multiplexer,
    workspace: *Workspace,
    peer: Io.net.Socket,
    stream: Stream,

    fn init(timeout_ms: u32) !PersistentTest {
        return init_policy(timeout_ms, false);
    }

    fn init_policy(timeout_ms: u32, close_on_eof: bool) !PersistentTest {
        const runtime = try std.testing.allocator.create(Runtime);
        errdefer std.testing.allocator.destroy(runtime);
        try runtime.init();
        errdefer runtime.deinit();
        const io = runtime.io();
        const multiplexer = try std.testing.allocator.create(mux.Multiplexer);
        errdefer std.testing.allocator.destroy(multiplexer);
        in_place.assign_defaults(@TypeOf(multiplexer.*), multiplexer);
        try multiplexer.start(io, .{ .address = .{ .ip4 = .loopback(0) } });
        errdefer multiplexer.stop(io) catch {};
        const workspace = try std.testing.allocator.create(Workspace);
        errdefer std.testing.allocator.destroy(workspace);
        const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        const peer = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
        errdefer peer.close(io);
        var bytes: [20]u8 = undefined;
        const syn = try packet.encode(.{
            .kind = .syn,
            .connection_id = 65535,
            .seq_nr = 7,
            .ack_nr = 0,
            .timestamp_us = 0,
            .timestamp_difference_us = 0,
            .window_size = 65536,
        }, &bytes);
        const address = try multiplexer.address(io);
        try peer.sendTimeout(io, &address, syn, deadline(try now_us(io) + 500000));
        const handle = try multiplexer.accept(io, try now_us(io) + 500000);
        const stream = try Stream.from_multiplexer(io, handle, .{
            .timeout_ms = timeout_ms,
            .close_on_eof = close_on_eof,
        }, workspace);
        _ = try peer.receiveTimeout(io, &bytes, deadline(try now_us(io) + 500000));
        return .{
            .runtime = runtime,
            .multiplexer = multiplexer,
            .workspace = workspace,
            .peer = peer,
            .stream = stream,
        };
    }

    fn deinit(self: *PersistentTest) void {
        const io = self.runtime.io();
        self.stream.deinit();
        self.peer.close(io);
        self.multiplexer.stop(io) catch {};
        self.runtime.deinit();
        std.testing.allocator.destroy(self.workspace);
        std.testing.allocator.destroy(self.multiplexer);
        std.testing.allocator.destroy(self.runtime);
    }

    fn finish_peer(self: *PersistentTest) !void {
        const io = self.runtime.io();
        var bytes: [1501]u8 = undefined;
        const finish_us = try now_us(io) + 500000;
        for (0..16) |_| {
            const received = try self.peer.receiveTimeout(io, &bytes, deadline(finish_us));
            const incoming = try packet.decode(received.data);
            if (incoming.kind != .fin) continue;
            var output: [20]u8 = undefined;
            const fin = try packet.encode(.{
                .kind = .fin,
                .connection_id = 0,
                .seq_nr = 9,
                .ack_nr = incoming.seq_nr,
                .timestamp_us = 0,
                .timestamp_difference_us = 0,
                .window_size = 65536,
            }, &output);
            try self.peer.sendTimeout(io, &self.stream.socket.address, fin, deadline(finish_us));
            return;
        }
        return error.TestFinMissing;
    }
};

test "uTP stream: a stalled shared socket drops one datagram instead of failing the write" {
    var fixture = try PersistentTest.init(3000);
    defer fixture.deinit();
    const io = fixture.runtime.io();
    fixture.multiplexer.mutex.lockUncancelable(io);
    fixture.multiplexer.transmitting = true;
    fixture.multiplexer.mutex.unlock(io);
    const started_us = try now_us(io);
    try fixture.stream.write_all_until("stalled", started_us + 2000000);
    try std.testing.expect(try now_us(io) - started_us >= mux.send_timeout_us_max);
    try std.testing.expectEqual(@as(u32, 1), fixture.stream.connection.send_count);
    try std.testing.expectEqual(@as(u32, 7), fixture.stream.connection.in_flight_bytes);
    fixture.multiplexer.mutex.lockUncancelable(io);
    fixture.multiplexer.transmitting = false;
    fixture.multiplexer.idle.broadcast(io);
    fixture.multiplexer.mutex.unlock(io);
    var bytes: [1501]u8 = undefined;
    const finish_us = try now_us(io) + 2500000;
    for (0..64) |_| {
        const operation_us = @min(finish_us, try now_us(io) + 100000);
        _ = fixture.stream.read_some(bytes[0..1], operation_us) catch |err| switch (err) {
            error.Timeout => {},
            else => return err,
        };
        const received = fixture.peer.receiveTimeout(io, &bytes, deadline(operation_us)) catch |err|
            switch (err) {
                error.Timeout => continue,
                else => return err,
            };
        const incoming = try packet.decode(received.data);
        if (incoming.kind != .data) continue;
        try std.testing.expectEqualSlices(u8, "stalled", incoming.payload);
        return;
    }
    return error.TestRetransmissionMissing;
}

test "uTP stream: a closing ACK refused for lack of system buffers does not fail the close" {
    const testing = @import("../../io/testing.zig");
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const peer = try local.bind(testing_io, .{ .mode = .dgram, .protocol = .udp });
    defer peer.close(testing_io);
    var refusal: testing.SendRefusal = undefined;
    const io = refusal.install(testing_io, .{ .period = 2 });
    defer refusal.uninstall();
    var stream = try test_closed_stream(io, workspace, peer.address);
    defer stream.deinit();
    const finish_us = try now_us(io) + 1000000;
    try std.testing.expect(try stream.repeat_close_ack(finish_us));
    try std.testing.expectEqual(@as(u32, 1), refusal.refused_count());
    var output: [64]u8 = undefined;
    const received = try peer.receiveTimeout(testing_io, &output, deadline(finish_us));
    try std.testing.expectEqual(packet.Kind.state, (try packet.decode(received.data)).kind);
}

const refused_finish_us = 1_500_000;
const refused_sends_max = 16;

test "uTP stream: a peer whose sends are all refused for lack of system buffers times out" {
    const testing = @import("../../io/testing.zig");
    var refusal: testing.SendRefusal = undefined;
    defer refusal.uninstall();
    var fixture = try PersistentTest.init(3000);
    defer fixture.deinit();
    fixture.stream.io = refusal.install(fixture.runtime.io(), .{ .period = 1 });
    const cpu = testing.CpuUse.start();
    const started_us = try now_us(testing_io);
    try fixture.stream.write_all_until("refused", started_us + refused_finish_us);
    try std.testing.expectError(
        error.Timeout,
        fixture.stream.finish_until(started_us + refused_finish_us),
    );
    try cpu.expect_mostly_idle();
    try std.testing.expect(try now_us(testing_io) - started_us < 2 * refused_finish_us);
    const refused = refusal.refused_count();
    try std.testing.expect(refused >= 2 and refused <= refused_sends_max);
    const counters = fixture.multiplexer.snapshot(testing_io);
    try std.testing.expectEqual(@as(u64, refused), counters.network_errors);
}

test "uTP stream: a dial whose sends are all refused for lack of system buffers times out" {
    const testing = @import("../../io/testing.zig");
    var refusal: testing.SendRefusal = undefined;
    const io = refusal.install(testing_io, .{ .period = 1 });
    defer refusal.uninstall();
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const cpu = testing.CpuUse.start();
    const started_us = try now_us(io);
    try std.testing.expectError(error.Timeout, Stream.connect(io, .{
        .address = .{ .ip4 = .loopback(9) },
        .timeout_ms = refused_finish_us / 1000,
    }, workspace));
    try cpu.expect_mostly_idle();
    try std.testing.expect(try now_us(io) - started_us < 2 * refused_finish_us);
    const refused = refusal.refused_count();
    try std.testing.expect(refused >= 1 and refused <= refused_sends_max);
}

test "uTP stream: persistent accepted stream renews bounded default reads and finishes" {
    var fixture = try PersistentTest.init(50);
    defer fixture.deinit();
    const io = fixture.runtime.io();
    try std.testing.expect(fixture.stream.finish_us == null);
    var output: [1]u8 = undefined;
    try std.testing.expectError(error.Timeout, fixture.stream.read_all(&output));
    try io.sleep(.fromMilliseconds(60), .awake);
    var bytes: [21]u8 = undefined;
    const data = try packet.encode(.{
        .kind = .data,
        .connection_id = 0,
        .seq_nr = 8,
        .ack_nr = fixture.stream.connection.send_next -% 1,
        .timestamp_us = 0,
        .timestamp_difference_us = 0,
        .window_size = 65536,
        .payload = "x",
    }, &bytes);
    try fixture.peer.sendTimeout(
        io,
        &fixture.stream.socket.address,
        data,
        deadline(try now_us(io) + 100000),
    );
    try fixture.stream.read_all(&output);
    try std.testing.expectEqualStrings("x", &output);
    try std.testing.expect(fixture.stream.connection.failure == null);
    var future = try io.concurrent(PersistentTest.finish_peer, .{&fixture});
    defer _ = future.cancel(io) catch {};
    try fixture.stream.finish();
    try future.await(io);
    try std.testing.expect(fixture.stream.closed);
    try std.testing.expectEqual(@as(u16, 0), fixture.multiplexer.snapshot(io).active);
    try std.testing.expectEqual(@as(u16, 1), fixture.multiplexer.snapshot(io).tombstones);
}

test "uTP stream: many small writes never fill the shared queue with acknowledgements" {
    var fixture = try PersistentTest.init(3000);
    defer fixture.deinit();
    const io = fixture.runtime.io();
    const finish_us = try now_us(io) + 2500000;
    const address = &fixture.stream.socket.address;
    for (0..mux.queue_packets_max + 2) |index| {
        try fixture.stream.write_all_until("piece", finish_us);
        var bytes: [packet.header_bytes + 5]u8 = undefined;
        const received = try fixture.peer.receiveTimeout(io, &bytes, deadline(finish_us));
        const sequence = (try packet.decode(received.data)).seq_nr;
        const last = index == mux.queue_packets_max + 1;
        const reply = try packet.encode(.{
            .kind = if (last) .data else .state,
            .connection_id = 0,
            .seq_nr = 8,
            .ack_nr = sequence,
            .timestamp_us = 0,
            .timestamp_difference_us = 0,
            .window_size = 65536,
            .payload = if (last) "have" else "",
        }, &bytes);
        try fixture.peer.sendTimeout(io, address, reply, deadline(finish_us));
        while (fixture.multiplexer.snapshot(io).queued == 0) {
            _ = try fixture.stream.operation_time(finish_us);
            try io.sleep(.fromMilliseconds(1), .awake);
        }
    }
    try std.testing.expectEqual(@as(u64, 0), fixture.multiplexer.snapshot(io).queue_full);
    var output: [4]u8 = undefined;
    try fixture.stream.read_all_until(&output, finish_us);
    try std.testing.expectEqualStrings("have", &output);
}

test "uTP stream: a late reader ends cleanly when the peer FIN and RESET wait together" {
    for ([_]bool{ true, false }) |finished| {
        var fixture = try PersistentTest.init_policy(500, true);
        defer fixture.deinit();
        const io = fixture.runtime.io();
        const finish_us = try now_us(io) + 500000;
        const kinds: []const packet.Kind = if (finished) &.{ .data, .fin, .reset } else &.{
            .data, .reset,
        };
        for (kinds, 8..) |kind, sequence| {
            var bytes: [packet.header_bytes + 4]u8 = undefined;
            const encoded = try packet.encode(.{
                .kind = kind,
                .connection_id = 0,
                .seq_nr = @intCast(sequence),
                .ack_nr = fixture.stream.connection.send_next -% 1,
                .timestamp_us = 0,
                .timestamp_difference_us = 0,
                .window_size = 65536,
                .payload = if (kind == .data) "tail" else "",
            }, &bytes);
            const address = &fixture.stream.socket.address;
            try fixture.peer.sendTimeout(io, address, encoded, deadline(finish_us));
        }
        while (fixture.multiplexer.snapshot(io).queued != kinds.len) {
            _ = try fixture.stream.operation_time(finish_us);
            try io.sleep(.fromMilliseconds(1), .awake);
        }
        var output: [4]u8 = undefined;
        if (!finished) {
            const outcome = fixture.stream.read_all(&output);
            try std.testing.expectError(error.ConnectionReset, outcome);
            continue;
        }
        try fixture.stream.read_all(&output);
        try std.testing.expectEqualStrings("tail", &output);
        try std.testing.expectError(error.EndOfStream, fixture.stream.read_all(&output));
        try fixture.stream.finish();
    }
}

test "uTP stream: persistent defaults and explicit timeouts never create unbounded operations" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var stream = try test_closed_stream(io, workspace, .{ .ip4 = .loopback(1) });
    defer stream.deinit();
    stream.finish_us = null;
    stream.operation_timeout_ms = 20;
    const before_us = try now_us(io);
    const first = try stream.timeout_deadline(.none);
    try std.testing.expect(first >= before_us + 20000 and first < before_us + 50000);
    try io.sleep(.fromMilliseconds(25), .awake);
    try std.testing.expect(try stream.default_finish() > first);
    stream.operation_timeout_ms = 0;
    try std.testing.expectError(error.InvalidTimeout, stream.default_finish());
    stream.operation_timeout_ms = 60001;
    try std.testing.expectError(error.InvalidTimeout, stream.default_finish());
    stream.operation_timeout_ms = null;
    try std.testing.expectError(error.InvalidTimeout, stream.default_finish());
    const exact = try now_us(io) + 5000;
    try std.testing.expectEqual(exact, try stream.timeout_deadline(deadline(exact)));
}

fn test_eof_policy(close_on_eof: bool) !void {
    var fixture = try PersistentTest.init_policy(500, close_on_eof);
    defer fixture.deinit();
    const io = fixture.runtime.io();
    const finish_us = try now_us(io) + 500000;
    var bytes: [1501]u8 = undefined;
    const fin = try packet.encode(.{
        .kind = .fin,
        .connection_id = 0,
        .seq_nr = 8,
        .ack_nr = fixture.stream.connection.send_next -% 1,
        .timestamp_us = 0,
        .timestamp_difference_us = 0,
        .window_size = 65536,
    }, &bytes);
    try fixture.peer.sendTimeout(io, &fixture.stream.socket.address, fin, deadline(finish_us));
    var output: [1]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 0), try fixture.stream.read_some(&output, finish_us));
    try std.testing.expectEqual(close_on_eof, fixture.stream.connection.finish_requested);
    if (!close_on_eof) try fixture.stream.write_all("tail");
    for (0..16) |_| {
        const incoming = try fixture.peer.receiveTimeout(io, &bytes, deadline(finish_us));
        const message = try packet.decode(incoming.data);
        if (!close_on_eof) {
            try std.testing.expect(message.kind != .fin);
            if (message.kind != .data) continue;
            try std.testing.expectEqualStrings("tail", message.payload);
            return;
        }
        if (message.ack_nr == 8) try std.testing.expectEqual(packet.Kind.fin, message.kind);
        if (message.kind != .fin) continue;
        const ack = try packet.encode(.{
            .kind = .state,
            .connection_id = 0,
            .seq_nr = 8,
            .ack_nr = message.seq_nr,
            .timestamp_us = 0,
            .timestamp_difference_us = 0,
            .window_size = 65536,
        }, &bytes);
        try fixture.peer.sendTimeout(io, &fixture.stream.socket.address, ack, deadline(finish_us));
        try fixture.stream.finish();
        try std.testing.expect(fixture.stream.connection.fin_acknowledged);
        return;
    }
    return error.TestClosePolicyMissing;
}

test "uTP stream: default EOF keeps half close while explicit policy combines FIN ACK" {
    try test_eof_policy(false);
    try test_eof_policy(true);
}

const Ipv6Echo = struct {
    listener: *Listener,
    workspace: *Workspace,
    closed: bool = false,

    fn run(self: *Ipv6Echo, io: Io) !void {
        var stream = try self.listener.accept(self.workspace);
        defer stream.deinit();
        var bytes: [4]u8 = undefined;
        try stream.read_all(&bytes);
        try std.testing.expectEqualStrings("ping", &bytes);
        try self.spoof(&stream);
        try stream.write_all("pong");
        try stream.finish_until(try execution_finish(io, 500));
        self.closed = stream.connection.state == .closed;
    }

    fn spoof(self: *Ipv6Echo, stream: *Stream) !void {
        _ = self;
        const local: Io.net.IpAddress = .{ .ip6 = .loopback(0) };
        const socket = try local.bind(stream.io, .{
            .mode = .dgram,
            .protocol = .udp,
            .ip6_only = true,
        });
        defer socket.close(stream.io);
        var bytes: [24]u8 = undefined;
        const data = try packet.encode(.{
            .kind = .data,
            .connection_id = stream.connection.send_id,
            .seq_nr = stream.connection.send_next,
            .ack_nr = stream.connection.receive_ack,
            .timestamp_us = 0,
            .timestamp_difference_us = 0,
            .window_size = 65536,
            .payload = "evil",
        }, &bytes);
        try socket.sendTimeout(stream.io, &stream.address, data, deadline(stream.finish_us.?));
    }
};

test "uTP stream: real IPv6 wildcard listener exchanges data FIN and releases its port" {
    const io = testing_io;
    const workspaces = try std.testing.allocator.create([2]Workspace);
    defer std.testing.allocator.destroy(workspaces);
    const any: Io.net.IpAddress = .{ .ip6 = .{ .bytes = @splat(0), .port = 0 } };
    var listener = try Listener.init(io, .{ .address = any, .timeout_ms = 3000 });
    defer listener.deinit();
    const bound = listener.address;
    const local4: Io.net.IpAddress = .{ .ip4 = .loopback(bound.getPort()) };
    const ipv4 = try local4.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer ipv4.close(io);
    var peer: Ipv6Echo = .{ .listener = &listener, .workspace = &workspaces[0] };
    var future = try io.concurrent(Ipv6Echo.run, .{ &peer, io });
    defer _ = future.cancel(io) catch {};
    var stream = try Stream.connect(io, .{
        .address = .{ .ip6 = .loopback(bound.getPort()) },
        .timeout_ms = 2000,
    }, &workspaces[1]);
    defer stream.deinit();
    try std.testing.expect(stream.socket.address == .ip6);
    try stream.write_all("ping");
    var bytes: [4]u8 = undefined;
    try stream.read_all(&bytes);
    try std.testing.expectEqualStrings("pong", &bytes);
    try stream.finish_until(try execution_finish(io, 500));
    try future.await(io);
    try std.testing.expect(peer.closed and stream.connection.state == .closed);
    try std.testing.expect(stream.ignored_packets >= 1);
    const rebound = try bound.bind(io, .{
        .mode = .dgram,
        .protocol = .udp,
        .ip6_only = true,
    });
    rebound.close(io);
}

test "uTP stream: hostile IPv6 addresses fail before workspace or socket access" {
    for ([_][]const u8{ "[::]:1", "[ff02::1]:1", "[::ffff:127.0.0.1]:1" }) |text| {
        try std.testing.expectError(error.UnsupportedPeerAddress, Stream.connect(testing_io, .{
            .address = try Io.net.IpAddress.parseLiteral(text),
            .timeout_ms = 1000,
        }, undefined));
    }
    try std.testing.expectError(error.ScopedAddressUnsupported, Stream.connect(testing_io, .{
        .address = try Io.net.IpAddress.parseLiteral("[fe80::1]:1"),
        .timeout_ms = 1000,
    }, undefined));
}

threadlocal var test_mtu_rejection: ?*TestMtuRejection = null;
const TestMtuRejection = struct {
    io: Io,
    stream: ?*Stream = null,
    rejected: u32 = 0,
    fallback: u32 = 0,
    saved: [1500]u8 = undefined,
    saved_len: usize = 0,
    seq_nr: u16 = 0,
    invalid_fallback: bool = false,

    fn await_batch(
        userdata: ?*anyopaque,
        batch: *Io.Batch,
        timeout: Io.Timeout,
    ) Io.Batch.AwaitConcurrentError!void {
        const context = test_mtu_rejection orelse return error.ConcurrencyUnavailable;
        if (context.stream) |stream| {
            const index = batch.submitted.head;
            if (index != .none and batch.submitted.tail == index and
                batch.pending.head == .none and batch.completed.head == .none)
            {
                const storage = &batch.storage[index.toIndex()];
                if (storage.submission.operation == .net_send) {
                    const outgoing = storage.submission.operation.net_send;
                    const same_socket = outgoing.socket_handle == stream.socket.handle;
                    if (same_socket and outgoing.messages.len == 1) {
                        const message = outgoing.messages[0];
                        const bytes = message.data_ptr[0..message.data_len];
                        const decoded = packet.decode(bytes) catch {
                            return error.ConcurrencyUnavailable;
                        };
                        const probe = socket_mtu.probe_active(&stream.socket) catch
                            return error.ConcurrencyUnavailable;
                        if (decoded.kind == .data and probe and decoded.payload.len > 800) {
                            @memcpy(context.saved[0..bytes.len], bytes);
                            context.saved_len = bytes.len;
                            context.seq_nr = decoded.seq_nr;
                            context.rejected += 1;
                            storage.* = .{ .completion = .{
                                .node = .{ .next = .none },
                                .result = .{ .net_send = .{ error.MessageOversize, 0 } },
                            } };
                            batch.submitted = .empty;
                            batch.completed = .{ .head = index, .tail = index };
                            return;
                        }
                        if (decoded.kind == .data and !probe and context.saved_len != 0 and
                            decoded.seq_nr == context.seq_nr)
                        {
                            context.fallback += 1;
                            if (!std.mem.eql(u8, context.saved[0..context.saved_len], bytes))
                                context.invalid_fallback = true;
                        }
                    }
                }
            }
        }
        return context.io.vtable.batchAwaitConcurrent(userdata, batch, timeout);
    }
};

test "uTP stream: native local MTU rejection retries identical bytes with fragmentation allowed" {
    if (builtin.os.tag != .macos and builtin.os.tag != .linux) return error.SkipZigTest;
    try test_local_mtu_rejection(.{ .ip4 = .loopback(0) });
    try test_local_mtu_rejection(.{ .ip6 = .loopback(0) });
}

fn test_local_mtu_rejection(address: Io.net.IpAddress) !void {
    const io = testing_io;
    var context: TestMtuRejection = .{ .io = io };
    test_mtu_rejection = &context;
    defer test_mtu_rejection = null;
    var vtable = io.vtable.*;
    vtable.batchAwaitConcurrent = TestMtuRejection.await_batch;
    const observed_io: Io = .{ .userdata = io.userdata, .vtable = &vtable };
    var listener = try Listener.init(observed_io, .{ .address = address, .timeout_ms = 3000 });
    defer listener.deinit();
    const peer = try address.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer peer.close(io);
    var encoded: [1500]u8 = undefined;
    const syn = try packet.encode(.{
        .kind = .syn,
        .connection_id = 10,
        .seq_nr = 7,
        .ack_nr = 0,
        .timestamp_us = 1,
        .timestamp_difference_us = 0,
        .window_size = 65536,
    }, &encoded);
    try peer.sendTimeout(io, &listener.address, syn, deadline(listener.finish_us));
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var stream = try listener.accept(workspace);
    defer stream.deinit();
    context.stream = &stream;
    try std.testing.expect(stream.connection.path_mtu.enabled);
    const reply = try peer.receiveTimeout(io, &encoded, deadline(stream.finish_us.?));
    var expected_seq = (try packet.decode(reply.data)).seq_nr;
    stream.connection.congestion.window_bytes = 76800;
    var source: [2000]u8 = undefined;
    for (&source, 0..) |*byte, index| byte.* = @truncate(index * 13 + index / 7);
    try stream.write_all(&source);
    var received: usize = 0;
    for (0..16) |_| {
        const message = try peer.receiveTimeout(io, &encoded, deadline(stream.finish_us.?));
        const data = try packet.decode(message.data);
        try std.testing.expectEqual(packet.Kind.data, data.kind);
        try std.testing.expectEqual(expected_seq, data.seq_nr);
        expected_seq +%= 1;
        try std.testing.expect(received + data.payload.len <= source.len);
        try std.testing.expectEqualSlices(
            u8,
            source[received..][0..data.payload.len],
            data.payload,
        );
        received += data.payload.len;
        if (received == source.len) break;
    }
    try std.testing.expectEqual(source.len, received);
    try std.testing.expectEqual(@as(u32, 1), context.rejected);
    try std.testing.expectEqual(@as(u32, 1), context.fallback);
    try std.testing.expect(!context.invalid_fallback);
    try std.testing.expect(!try socket_mtu.probe_active(&stream.socket));
}

const PassiveFinishPeer = struct {
    io: Io,
    socket: Io.net.Socket,
    destination: Io.net.IpAddress,
    connection_id: u16,
    remote_fin: u16,
    finish_us: u64,
    lose_first_ack: bool,
    fins: usize = 0,
    fin_current: bool = false,

    fn run(self: *PassiveFinishPeer) !void {
        var bytes: [1501]u8 = undefined;
        for (0..16) |_| {
            const received = try self.socket.receiveTimeout(
                self.io,
                &bytes,
                deadline(self.finish_us),
            );
            const message = try packet.decode(received.data);
            if (message.kind != .fin) continue;
            try expect_fin_ack(self.remote_fin, message.ack_nr);
            if (self.fins == 0) self.fin_current = message.ack_nr == self.remote_fin;
            self.fins += 1;
            if (self.lose_first_ack and self.fins == 1) continue;
            const response = try packet.encode(.{
                .kind = .state,
                .connection_id = self.connection_id,
                .seq_nr = self.remote_fin,
                .ack_nr = message.seq_nr,
                .timestamp_us = 0,
                .timestamp_difference_us = 0,
                .window_size = 65536,
            }, &bytes);
            return self.socket.sendTimeout(
                self.io,
                &self.destination,
                response,
                deadline(self.finish_us),
            );
        }
        return error.MissingPassiveFin;
    }
};

fn expect_fin_ack(remote_fin: u16, ack_nr: u16) !void {
    const drain_may_expire_first = builtin.os.tag == .windows;
    if (drain_may_expire_first and remote_fin -% ack_nr <= 2) return;
    try std.testing.expectEqual(remote_fin, ack_nr);
}

test "uTP stream: queued peer FIN is confirmed without waiting through active close grace" {
    try test_passive_stream(false);
    try test_passive_stream(true);
}

fn wait_delivered(io: Io, sender: Io.net.Socket, finish_us: u64) !void {
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const receiver = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer receiver.close(io);
    try sender.sendTimeout(io, &receiver.address, "marker", deadline(finish_us));
    var bytes: [16]u8 = undefined;
    const received = try receiver.receiveTimeout(io, &bytes, deadline(finish_us));
    try std.testing.expectEqualStrings("marker", received.data);
}

fn test_passive_stream(lose_first_ack: bool) !void {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const peer = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer peer.close(io);
    var stream = try test_closed_stream(io, workspace, peer.address);
    defer stream.deinit();
    stream.connection.state = .connected;
    stream.connection.remote_fin = false;
    stream.connection.fin_acknowledged = false;
    stream.connection.finish_requested = false;
    stream.connection.fin_queued = false;
    const start_us = try now_us(io);
    const finish_us = start_us + 3000000;
    var bytes: [1500]u8 = undefined;
    var remote: packet.Packet = .{
        .kind = .data,
        .connection_id = stream.connection.receive_id,
        .seq_nr = stream.connection.receive_ack +% 1,
        .ack_nr = stream.connection.send_base -% 1,
        .timestamp_us = 0,
        .timestamp_difference_us = 0,
        .window_size = 65536,
        .payload = "tail",
    };
    try peer.sendTimeout(
        io,
        &stream.socket.address,
        try packet.encode(remote, &bytes),
        deadline(finish_us),
    );
    remote.kind = .fin;
    remote.seq_nr +%= 1;
    remote.payload = "";
    try peer.sendTimeout(
        io,
        &stream.socket.address,
        try packet.encode(remote, &bytes),
        deadline(finish_us),
    );
    try wait_delivered(io, peer, finish_us);
    var task: PassiveFinishPeer = .{
        .io = io,
        .socket = peer,
        .destination = stream.socket.address,
        .connection_id = stream.connection.receive_id,
        .remote_fin = remote.seq_nr,
        .finish_us = finish_us,
        .lose_first_ack = lose_first_ack,
    };
    var future = try io.concurrent(PassiveFinishPeer.run, .{&task});
    defer _ = future.cancel(io) catch {};
    try stream.finish();
    try future.await(io);
    try std.testing.expectEqual(task.fin_current, stream.connection.close_confirmed());
    if (task.fin_current) try std.testing.expect(try now_us(io) - start_us < 1250000);
    try std.testing.expectEqual(@as(usize, if (lose_first_ack) 2 else 1), task.fins);
    var output: [4]u8 = undefined;
    try std.testing.expectEqual(output.len, try stream.connection.read(&output));
    try std.testing.expectEqualStrings("tail", &output);
}

test "uTP stream: final ACK retries honor expired operation and global deadlines" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const peer = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer peer.close(io);
    var stream = try test_closed_stream(io, workspace, peer.address);
    defer stream.deinit();
    const started_us = try now_us(io);
    var bytes: [packet.packet_bytes_max]u8 = undefined;
    for ([_]bool{ false, true }) |global_expired| {
        stream.finish_us = if (global_expired) started_us - 1 else started_us + 1000000;
        const finish_us = if (global_expired) started_us + 1000000 else started_us - 1;
        try std.testing.expect(!try stream.repeat_close_ack(finish_us));
        try std.testing.expectError(
            error.Timeout,
            peer.receiveTimeout(io, &bytes, deadline(try now_us(io) + 10000)),
        );
    }
}

test "uTP stream: outgoing constructor rejects without releasing an incoming handle" {
    var fixture = try PersistentTest.init(50);
    defer fixture.deinit();
    const io = fixture.runtime.io();
    const handle = fixture.stream.multiplexed orelse return error.TestAcceptMissing;
    try std.testing.expectError(error.InvalidUtpDirection, Stream.connect_multiplexer(
        io,
        handle,
        .{ .timeout_ms = 50 },
        fixture.workspace,
    ));
    var bytes: [packet.header_bytes]u8 = undefined;
    _ = try fixture.multiplexer.inspect(handle, io, &bytes);
}

test "uTP stream: expired shared dial releases reservation without sending SYN" {
    var fixture = try PersistentTest.init(50);
    defer fixture.deinit();
    const io = fixture.runtime.io();
    const handle = try fixture.multiplexer.reserve_outgoing(io, .{
        .address = fixture.peer.address,
        .connection_id = 10,
        .finish_us = try now_us(io) + 500000,
    });
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    try std.testing.expectError(error.Timeout, Stream.connect_multiplexer(
        io,
        handle,
        .{ .timeout_ms = 50, .finish_us = try now_us(io) - 1 },
        workspace,
    ));
    var bytes: [packet.header_bytes]u8 = undefined;
    try std.testing.expectError(error.StaleUtpHandle, fixture.multiplexer.inspect(
        handle,
        io,
        &bytes,
    ));
    try std.testing.expectError(error.Timeout, fixture.peer.receiveTimeout(
        io,
        &bytes,
        deadline(try now_us(io) + 10000),
    ));
}

test "uTP stream: duplicate outgoing constructor cannot release the first owner's token" {
    var fixture = try PersistentTest.init(50);
    defer fixture.deinit();
    const io = fixture.runtime.io();
    const handle = try fixture.multiplexer.reserve_outgoing(io, .{
        .address = fixture.peer.address,
        .connection_id = 10,
        .finish_us = try now_us(io) + 500000,
    });
    defer fixture.multiplexer.release(handle, io);
    _ = try fixture.multiplexer.claim_outgoing(handle, io);
    try std.testing.expectError(error.UtpDialClaimed, Stream.connect_multiplexer(
        io,
        handle,
        .{ .timeout_ms = 50 },
        fixture.workspace,
    ));
    var bytes: [packet.header_bytes]u8 = undefined;
    const initial = try fixture.multiplexer.inspect(handle, io, &bytes);
    try std.testing.expectEqual(mux.Direction.outgoing, initial.direction);
}
