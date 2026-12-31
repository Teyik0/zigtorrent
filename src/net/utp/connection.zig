const std = @import("std");
const builtin = @import("builtin");
const packet = @import("packet.zig");
const congestion = @import("congestion.zig");
const path_mtu_module = @import("path_mtu.zig");
const reorder = @import("reorder.zig");
const packet_buffers = @import("packet_buffers.zig");
const receive_window = @import("receive_window.zig");

pub const slots_max = receive_bytes_max / 1024;
pub const send_slots_max = 256;
pub const receive_bytes_max = if (builtin.os.tag == .windows) 512 * 1024 else 2 * 1024 * 1024;
pub const receive_window_bytes_min = 512 * 1024;
pub const payload_bytes_default = congestion.payload_bytes_max;
pub const payload_bytes_max = path_mtu_module.payload_bytes_max;
pub const transmissions_max = 8;
pub const zero_window_probe_us = 15000000;
pub const State = enum { syn_sent, connected, closing, closed, failed };
pub const Failure = error{ ConnectionReset, Timeout, ClockWentBackwards };
const SlotIndex = std.math.IntFittingRange(0, send_slots_max - 1);
const IncomingSlots = reorder.Slots(slots_max);
const ReceiveIndex = IncomingSlots.Index;
const sack_piggyback_bytes = 8;
pub const ack_held_packets_max = 32;
const ack_held_payload_bytes_min = 1024;
const ReceiveWindow = receive_window.Window(.{
    .bytes_min = receive_window_bytes_min,
    .bytes_max = receive_bytes_max,
});
pub const resends_default = transmissions_max - 1;
pub const connect_timeout_us_default = 1000000;
pub const connect_timeout_us_max = 60000000;

pub const Tuning = struct {
    congestion: congestion.Tuning = .{},
    syn_resends: u8 = resends_default,
    fin_resends: u8 = resends_default,
    num_resends: u8 = resends_default,
    connect_timeout_us: u32 = connect_timeout_us_default,

    pub fn valid(self: Tuning) bool {
        if (!self.congestion.valid()) return false;
        if (self.connect_timeout_us == 0 or self.connect_timeout_us > connect_timeout_us_max)
            return false;
        for ([_]u8{ self.syn_resends, self.fin_resends, self.num_resends }) |resends| {
            if (resends == 0 or resends >= transmissions_max) return false;
        }
        return true;
    }

    fn transmissions_limit(self: Tuning, kind: packet.Kind) u8 {
        const resends = switch (kind) {
            .syn => self.syn_resends,
            .fin => self.fin_resends,
            else => self.num_resends,
        };
        return resends + 1;
    }
};

pub const TuningSource = struct {
    mutex: std.Io.Mutex = .init,
    generation: std.atomic.Value(u32) = .init(0),
    tuning: Tuning = .{},

    pub fn publish(self: *TuningSource, io: std.Io, tuning: Tuning) !void {
        if (!tuning.valid()) return error.InvalidUtpSettings;
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (std.meta.eql(self.tuning, tuning)) return;
        self.tuning = tuning;
        _ = self.generation.fetchAdd(1, .release);
    }

    pub fn read(self: *TuningSource, io: std.Io) Tuning {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return self.tuning;
    }
};

pub const Options = struct {
    connection_id: u16 = 0,
    seq_nr: u16,
    now_us: u64,
    enable_path_mtu: bool = false,
    tuning: Tuning = .{},
};

const incoming_payload_bytes_max = packet.packet_bytes_max - packet.header_bytes;

const Outgoing = struct {
    buffer: SlotIndex,
    length: u16,
    seq_nr: u16,
    kind: packet.Kind,
    transmissions: u8,
    acknowledged: bool,
    resend: bool,
    fast_retransmitted: bool,
    fast_resend_pending: bool,
    sent_at_us: u64,
};

const Incoming = struct {
    buffer: ReceiveIndex,
    length: u16,
    seq_nr: u16,
    fin: bool,
};

pub const Workspace = struct {
    outgoing: [send_slots_max]Outgoing,
    incoming: [slots_max]Incoming,
    outgoing_buffers: packet_buffers.Buffers(send_slots_max),
    outgoing_bytes: [send_slots_max][payload_bytes_max]u8,
    incoming_buffers: packet_buffers.Buffers(slots_max),
    incoming_bytes: [slots_max][incoming_payload_bytes_max]u8,
    application: [receive_bytes_max]u8,
    datagram: [packet.packet_bytes_max]u8,

    fn reset(self: *Workspace) void {
        for (&self.outgoing) |*entry| entry.transmissions = 0;
        self.outgoing_buffers.reset();
        self.incoming_buffers.reset();
    }
};

pub const Connection = struct {
    workspace: *Workspace,
    tuning: Tuning = .{},
    state: State,
    receive_id: u16,
    send_id: u16,
    congestion: congestion.Controller,
    path_mtu: path_mtu_module.Controller = .{},
    send_next: u16,
    send_base: u16,
    send_count: u16 = 0,
    delivery_progress_us: u64 = 0,
    in_flight_bytes: u32 = 0,
    incoming_slots: IncomingSlots = .{},
    receive_ack: u16 = 0,
    received_syn: ?u16 = null,
    synack_sequence: ?u16 = null,
    read_start: u32 = 0,
    read_length: u32 = 0,
    reorder_bytes: u32 = 0,
    receive_window: ReceiveWindow = .{},
    remote_window: u32 = receive_bytes_max,
    reply_delay_us: u32 = 0,
    last_now_us: u64,
    last_probe_us: u64,
    pacing_updated_us: u64 = 0,
    pacing_credit_q32: u64 = congestion.pacing_credit_max,
    ack_due: bool = false,
    ack_delay_us: u32 = 0,
    ack_deadline_us: ?u64 = null,
    ack_held_packets: u16 = 0,
    finish_requested: bool = false,
    fin_queued: bool = false,
    fin_acknowledged: bool = false,
    fin_acknowledges_remote: bool = false,
    remote_fin: bool = false,
    defer_fin_ack: bool = false,
    duplicate_acks: u8 = 0,
    timeout_rounds: u8 = 0,
    output_length: u16 = 0,
    output_slot: ?SlotIndex = null,
    output_probe: bool = false,
    failure: ?Failure = null,
    payload_bytes_sent: u64 = 0,
    payload_bytes_received: u64 = 0,

    pub fn start_client(workspace: *Workspace, options: Options) !Connection {
        if (!options.tuning.valid()) return error.InvalidUtpSettings;
        workspace.reset();
        var self: Connection = .{
            .workspace = workspace,
            .state = .syn_sent,
            .receive_id = options.connection_id,
            .send_id = options.connection_id +% 1,
            .tuning = options.tuning,
            .congestion = connecting_congestion(options),
            .path_mtu = .init(.{
                .enabled = options.enable_path_mtu,
                .now_us = options.now_us,
            }),
            .send_next = options.seq_nr,
            .send_base = options.seq_nr,
            .last_now_us = options.now_us,
            .last_probe_us = options.now_us,
            .pacing_updated_us = options.now_us,
        };
        self.enqueue(.syn, &.{});
        return self;
    }

    pub fn accept(workspace: *Workspace, bytes: []const u8, options: Options) !Connection {
        const syn = try packet.decode(bytes);
        if (syn.kind != .syn) return error.InvalidHandshake;
        if (!options.tuning.valid()) return error.InvalidUtpSettings;
        workspace.reset();
        return .{
            .workspace = workspace,
            .state = .connected,
            .receive_id = syn.connection_id +% 1,
            .send_id = syn.connection_id,
            .tuning = options.tuning,
            .congestion = tuned_congestion(options),
            .path_mtu = .init(.{
                .enabled = options.enable_path_mtu,
                .now_us = options.now_us,
            }),
            .send_next = options.seq_nr,
            .send_base = options.seq_nr,
            .receive_ack = syn.seq_nr,
            .received_syn = syn.seq_nr,
            .synack_sequence = options.seq_nr,
            .remote_window = syn.window_size,
            .reply_delay_us = timestamp_delay(options.now_us, syn.timestamp_us),
            .last_now_us = options.now_us,
            .last_probe_us = options.now_us,
            .pacing_updated_us = options.now_us,
            .ack_due = true,
        };
    }

    pub fn retune(self: *Connection, tuning: Tuning) !void {
        if (!tuning.valid()) return error.InvalidUtpSettings;
        self.tuning = tuning;
        self.congestion.tuning = tuning.congestion;
    }

    pub fn ingest(self: *Connection, bytes: []const u8, now_us: u64) !void {
        try self.mutable(now_us);
        const incoming = try packet.decode(bytes);
        if (incoming.kind == .syn) return self.duplicate_syn(incoming, now_us);
        if (incoming.connection_id != self.receive_id) return error.WrongConnectionId;
        if (incoming.kind == .reset) {
            if (!self.reset_acknowledges_sent(incoming.ack_nr)) return;
            if (!self.exchange_confirmed()) return self.poison(error.ConnectionReset);
            return self.close_after_reset();
        }
        if (self.state == .syn_sent) return self.establish(incoming, now_us);
        self.synack_sequence = null;
        if (self.remote_window != 0 and incoming.window_size == 0) self.last_probe_us = now_us;
        self.reply_delay_us = timestamp_delay(now_us, incoming.timestamp_us);
        try self.acknowledge(incoming, now_us);
        self.remote_window = incoming.window_size;
        if (incoming.kind == .data or incoming.kind == .fin) {
            self.payload_bytes_received +|= incoming.payload.len;
            self.receive(incoming, now_us);
        }
        self.update_state();
    }

    pub fn tick(self: *Connection, now_us: u64) !void {
        try self.mutable(now_us);
        for (0..self.send_count) |offset| {
            const entry = self.outgoing(offset);
            if (entry.acknowledged or entry.transmissions == 0 or entry.resend) continue;
            if (now_us - entry.sent_at_us < self.congestion.rto_us) return;
            const limit = self.tuning.transmissions_limit(entry.kind);
            if (self.timeout_rounds >= limit) return self.poison(error.Timeout);
            self.timeout_rounds += 1;
            self.duplicate_acks = 0;
            self.settle_pacing(now_us);
            const mtu_failure = try self.path_mtu.failed(entry.seq_nr, now_us);
            if (!mtu_failure or self.other_outstanding(entry.seq_nr))
                try self.congestion.lost(now_us, true);
            for (0..self.send_count) |index| {
                const lost = self.outgoing(index);
                if (lost.transmissions != 0 and !lost.acknowledged) {
                    _ = try self.path_mtu.failed(lost.seq_nr, now_us);
                    self.mark_for_resend(lost);
                }
            }
            return;
        }
    }

    pub fn poll(self: *Connection, now_us: u64) !?[]const u8 {
        try self.clock(now_us);
        if (self.output_length != 0) return self.workspace.datagram[0..self.output_length];
        try self.tick(now_us);
        self.queue_fin();
        if (self.ack_deadline_us) |deadline_us| if (now_us >= deadline_us) self.require_ack();
        const prefer_fin = self.defer_fin_ack and self.remote_fin and self.fin_queued and
            !self.fin_acknowledged;
        const standalone_ack = self.synack_sequence != null or self.remote_fin;
        if (self.ack_due and standalone_ack and !prefer_fin)
            return try self.emit(null, now_us, false);
        const flight = self.in_flight();
        for (0..self.send_count) |offset| {
            const entry = self.outgoing(offset);
            if (entry.acknowledged or (entry.transmissions != 0 and !entry.resend)) continue;
            const cost: u32 = @max(entry.length, 1);
            const probe = self.remote_window < cost and flight == 0 and
                now_us - self.last_probe_us >= zero_window_probe_us;
            if (entry.kind != .syn) {
                const allowed = if (probe)
                    self.pacing_credit_allows(cost, now_us)
                else
                    self.outgoing_allowed(entry, flight, now_us);
                if (!allowed) return if (self.ack_due) try self.emit(null, now_us, false) else null;
            }
            if (entry.transmissions >= self.tuning.transmissions_limit(entry.kind))
                return self.poison(error.Timeout);
            return try self.emit(@truncate(entry.seq_nr), now_us, probe);
        }
        return if (self.ack_due) try self.emit(null, now_us, false) else null;
    }

    pub fn wait_deadline(self: *Connection, now_us: u64, finish_us: u64) !u64 {
        try self.clock(now_us);
        if (finish_us <= now_us) return finish_us;
        if (self.output_length != 0 or self.ack_due) return now_us;
        var wake_us = @min(finish_us, self.ack_deadline_us orelse finish_us);
        if (wake_us <= now_us) return now_us;
        for (0..self.send_count) |offset| {
            const entry = self.outgoing(offset);
            if (entry.acknowledged or entry.transmissions == 0 or entry.resend) continue;
            wake_us = @min(wake_us, @max(now_us, entry.sent_at_us +| self.congestion.rto_us));
            break;
        }
        if (self.send_deadline(now_us)) |send_us| wake_us = @min(wake_us, send_us);
        return wake_us;
    }

    fn send_deadline(self: *Connection, now_us: u64) ?u64 {
        const flight = self.in_flight();
        for (0..self.send_count) |offset| {
            const entry = self.outgoing(offset);
            if (entry.acknowledged or (entry.transmissions != 0 and !entry.resend)) continue;
            if (entry.kind == .syn) return now_us;
            const cost: u32 = @max(entry.length, 1);
            if (self.remote_window < cost and flight == 0) {
                return @max(
                    self.pacing_deadline(cost, now_us),
                    self.last_probe_us +| zero_window_probe_us,
                );
            }
            if (self.outgoing_allowed(entry, flight, now_us)) return now_us;
            const send_us = self.pacing_deadline(cost, now_us);
            return if (self.outgoing_allowed(entry, flight, send_us)) send_us else null;
        }
        return null;
    }

    fn pacing_deadline(self: *const Connection, cost_bytes: u32, now_us: u64) u64 {
        if (self.pacing_credit_allows(cost_bytes, now_us)) return now_us;
        const charged = @as(u64, cost_bytes) * congestion.pacing_scale;
        const missing = charged - self.pacing_credit_q32;
        const rtt_us = if (self.congestion.smoothed_rtt_us != 0)
            self.congestion.smoothed_rtt_us
        else
            self.congestion.rto_us;
        const numerator = @as(u128, missing) * @max(rtt_us, 1);
        const denominator = @as(u128, self.congestion.window_bytes) * congestion.pacing_scale;
        const wait_us = @min((numerator + denominator - 1) / denominator, std.math.maxInt(u64));
        return @max(now_us, self.pacing_updated_us +| @as(u64, @intCast(wait_us)));
    }

    pub fn sent(self: *Connection, now_us: u64) !void {
        try self.clock(now_us);
        if (self.output_length == 0) return error.InvalidTransportState;
        if (self.output_slot) |index| {
            const entry = &self.workspace.outgoing[index];
            self.path_mtu.sent(entry.seq_nr);
            if (entry.kind == .fin and entry.transmissions == 0)
                self.fin_acknowledges_remote = self.remote_fin;
            self.in_flight_bytes += @max(entry.length, 1);
            entry.transmissions += 1;
            entry.sent_at_us = now_us;
            entry.resend = false;
            entry.fast_resend_pending = false;
            self.payload_bytes_sent +|= entry.length;
            self.settle_pacing(now_us);
            const charged = @as(u64, @max(entry.length, 1)) * congestion.pacing_scale;
            self.pacing_credit_q32 -|= charged;
        }
        if (self.output_probe) self.last_probe_us = now_us;
        self.ack_due = false;
        self.ack_deadline_us = null;
        self.ack_held_packets = 0;
        self.output_length = 0;
        self.output_slot = null;
        self.output_probe = false;
    }

    pub fn write(self: *Connection, bytes: []const u8, now_us: u64) !usize {
        try self.mutable(now_us);
        if (self.state == .syn_sent) return error.ConnectionNotReady;
        if (self.finish_requested or self.state == .closed) return error.ConnectionClosed;
        var accepted = self.append_unsent(bytes);
        while (accepted < bytes.len and self.send_count < send_slots_max) {
            const count = try self.path_mtu.choose(.{
                .seq_nr = self.send_next,
                .available_bytes = bytes.len - accepted,
                .window_bytes = @min(self.remote_window, self.congestion.window_bytes),
                .now_us = now_us,
            });
            self.enqueue(.data, bytes[accepted..][0..count]);
            accepted += count;
        }
        return accepted;
    }

    fn append_unsent(self: *Connection, bytes: []const u8) usize {
        if (self.send_count == 0 or bytes.len == 0) return 0;
        const entry = self.outgoing(self.send_count - 1);
        if (entry.kind != .data or entry.transmissions != 0 or
            self.path_mtu.is_probe(entry.seq_nr)) return 0;
        const limit = if (self.path_mtu.enabled)
            self.path_mtu.floor_payload_bytes
        else
            payload_bytes_default;
        if (entry.length >= limit) return 0;
        const count = @min(bytes.len, limit - entry.length);
        @memcpy(self.outgoing_payload(entry)[entry.length..][0..count], bytes[0..count]);
        entry.length += @intCast(count);
        return count;
    }

    pub fn read(self: *Connection, output: []u8) !usize {
        if (self.output_length != 0) return error.EngineBusy;
        if (self.failure) |err| return err;
        const window_before = self.window();
        const count = @min(output.len, self.read_length);
        const first = @min(count, receive_bytes_max - self.read_start);
        @memcpy(output[0..first], self.workspace.application[self.read_start..][0..first]);
        @memcpy(output[first..count], self.workspace.application[0 .. count - first]);
        self.read_start = @intCast((self.read_start + count) % receive_bytes_max);
        self.read_length -= @intCast(count);
        if (self.read_length == 0) self.read_start = 0;
        if (count != 0) self.consumed(window_before);
        return count;
    }

    pub fn discard_received(self: *Connection) void {
        if (self.output_length != 0 or self.failure != null) return;
        while (self.read_length != 0) {
            const window_before = self.window();
            self.read_start = 0;
            self.read_length = 0;
            self.consumed(window_before);
        }
    }

    fn consumed(self: *Connection, window_before: u32) void {
        const half_bytes = self.receive_window.limit_bytes / 2;
        self.promote();
        if (window_before < packet.packet_bytes_max - packet.header_bytes or
            (window_before < half_bytes and self.window() >= half_bytes))
            self.ack_due = true;
    }

    pub fn finish(self: *Connection, now_us: u64) !void {
        try self.mutable(now_us);
        if (self.state == .syn_sent) return error.ConnectionNotReady;
        self.finish_requested = true;
        self.queue_fin();
        self.update_state();
    }

    pub fn outbound_finished(self: *const Connection) bool {
        return self.fin_acknowledged and self.send_count == 0;
    }

    pub fn syn_transmitted(self: *const Connection) bool {
        const syn = &self.workspace.outgoing[self.send_base % send_slots_max];
        return syn.kind == .syn and syn.transmissions != 0;
    }

    fn exchange_confirmed(self: *Connection) bool {
        if (!self.remote_fin) return false;
        if (self.send_count == 0) return true;
        return self.send_count == 1 and self.outgoing(0).kind == .fin;
    }

    fn close_after_reset(self: *Connection) void {
        if (self.send_count != 0) self.confirm_fin();
        self.finish_requested = true;
        self.fin_queued = true;
        self.fin_acknowledged = true;
        self.fin_acknowledges_remote = true;
        self.update_state();
    }

    fn confirm_fin(self: *Connection) void {
        const fin = self.outgoing(0);
        std.debug.assert(fin.kind == .fin and self.send_count == 1);
        if (fin.transmissions != 0 and !fin.resend) self.release_flight(fin);
        fin.acknowledged = true;
        fin.resend = false;
        self.workspace.outgoing_buffers.release(fin.buffer);
        self.send_base +%= 1;
        self.send_count = 0;
    }

    pub fn close_confirmed(self: *const Connection) bool {
        return self.state == .closed and self.fin_acknowledges_remote;
    }

    pub fn eof(self: *const Connection) bool {
        return self.remote_fin and self.read_length == 0;
    }

    fn clock(self: *Connection, now_us: u64) !void {
        if (self.failure) |err| return err;
        if (now_us < self.last_now_us) return self.poison(error.ClockWentBackwards);
        self.last_now_us = now_us;
    }

    fn mutable(self: *Connection, now_us: u64) !void {
        if (self.output_length != 0) return error.EngineBusy;
        try self.clock(now_us);
    }

    fn poison(self: *Connection, err: Failure) Failure {
        self.state = .failed;
        self.failure = err;
        return err;
    }

    fn duplicate_syn(self: *Connection, incoming: packet.Packet, now_us: u64) !void {
        if (incoming.connection_id != self.send_id or self.received_syn != incoming.seq_nr)
            return error.InvalidHandshake;
        self.reply_delay_us = timestamp_delay(now_us, incoming.timestamp_us);
        self.ack_due = true;
    }

    fn reset_acknowledges_sent(self: *const Connection, ack_nr: u16) bool {
        return ack_nr -% (self.send_base -% 1) <= @as(u32, self.send_count) + 1;
    }

    fn establish(self: *Connection, incoming: packet.Packet, now_us: u64) !void {
        if (incoming.kind != .state) return;
        const syn = self.outgoing(0);
        if (incoming.ack_nr != syn.seq_nr or syn.transmissions == 0) return;
        self.receive_ack = incoming.seq_nr -% 1;
        self.reply_delay_us = timestamp_delay(now_us, incoming.timestamp_us);
        try self.acknowledge(incoming, now_us);
        self.remote_window = incoming.window_size;
        self.state = .connected;
    }

    fn enqueue(self: *Connection, kind: packet.Kind, bytes: []const u8) void {
        std.debug.assert(self.send_count < send_slots_max);
        const slot: SlotIndex = @truncate(self.send_next);
        const entry = &self.workspace.outgoing[slot];
        entry.buffer = self.workspace.outgoing_buffers.take();
        @memcpy(self.outgoing_payload(entry)[0..bytes.len], bytes);
        entry.length = @intCast(bytes.len);
        entry.seq_nr = self.send_next;
        entry.kind = kind;
        entry.transmissions = 0;
        entry.acknowledged = false;
        entry.resend = false;
        entry.fast_resend_pending = false;
        entry.fast_retransmitted = false;
        entry.sent_at_us = 0;
        self.send_next +%= 1;
        self.send_count += 1;
    }

    fn queue_fin(self: *Connection) void {
        if (!self.finish_requested or self.fin_queued or self.send_count == send_slots_max) return;
        if (self.defer_fin_ack and self.send_count != 0) return;
        self.enqueue(.fin, &.{});
        self.fin_queued = true;
        self.state = .closing;
    }

    fn outgoing(self: *Connection, offset: usize) *Outgoing {
        const sequence = self.send_base +% @as(u16, @intCast(offset));
        return &self.workspace.outgoing[sequence % send_slots_max];
    }

    fn outgoing_payload(self: *Connection, entry: *const Outgoing) *[payload_bytes_max]u8 {
        return &self.workspace.outgoing_bytes[entry.buffer];
    }

    fn incoming_active(self: *const Connection, slot: ReceiveIndex) bool {
        return self.incoming_slots.active(slot);
    }

    fn outgoing_allowed(
        self: *const Connection,
        entry: *const Outgoing,
        flight: u32,
        now_us: u64,
    ) bool {
        const cost_bytes: u32 = @max(entry.length, 1);
        if (entry.fast_resend_pending) {
            if (@as(u64, cost_bytes) + flight > self.remote_window) return false;
            return self.window_clocked(cost_bytes, flight) or
                self.pacing_credit_allows(cost_bytes, now_us);
        }
        return self.send_allowed(cost_bytes, flight, now_us);
    }

    fn send_allowed(self: *const Connection, cost_bytes: u32, flight: u32, now_us: u64) bool {
        const total = @as(u64, cost_bytes) + flight;
        if (total > self.remote_window) return false;
        if (self.window_clocked(cost_bytes, flight)) return true;
        return total <= self.congestion.window_bytes and
            self.pacing_credit_allows(cost_bytes, now_us);
    }

    fn window_clocked(self: *const Connection, cost_bytes: u32, flight: u32) bool {
        return flight == 0 and cost_bytes > self.congestion.window_bytes;
    }

    fn pacing_credit_allows(self: *const Connection, cost_bytes: u32, now_us: u64) bool {
        if (self.congestion.window_bytes >= @max(payload_bytes_default, cost_bytes)) return true;
        const charged = @as(u64, cost_bytes) * congestion.pacing_scale;
        return charged <= self.available_pacing_credit(now_us);
    }

    fn available_pacing_credit(self: *const Connection, now_us: u64) u64 {
        const elapsed_us = now_us -| self.pacing_updated_us;
        const refill = self.congestion.pacing_refill_q32(elapsed_us);
        const credit = @as(u128, self.pacing_credit_q32) + refill;
        return @intCast(@min(credit, self.pacing_credit_limit()));
    }

    fn pacing_credit_limit(self: *const Connection) u64 {
        const limit = if (self.path_mtu.enabled) payload_bytes_max else payload_bytes_default;
        return @as(u64, limit) * congestion.pacing_scale;
    }

    fn settle_pacing(self: *Connection, now_us: u64) void {
        self.pacing_credit_q32 = self.available_pacing_credit(now_us);
        self.pacing_updated_us = now_us;
    }

    fn other_outstanding(self: *Connection, seq_nr: u16) bool {
        for (0..self.send_count) |offset| {
            const entry = self.outgoing(offset);
            if (entry.seq_nr != seq_nr and entry.transmissions != 0 and !entry.acknowledged)
                return true;
        }
        return false;
    }

    pub fn output_path_probe(self: *const Connection) bool {
        const index = self.output_slot orelse return false;
        return self.output_length != 0 and
            self.path_mtu.is_probe(self.workspace.outgoing[index].seq_nr);
    }

    pub fn reject_path_probe(self: *Connection, now_us: u64) !bool {
        try self.clock(now_us);
        if (!self.output_path_probe()) return false;
        const index = self.output_slot orelse return false;
        return self.path_mtu.failed(self.workspace.outgoing[index].seq_nr, now_us);
    }

    fn in_flight(self: *const Connection) u32 {
        return self.in_flight_bytes;
    }

    fn mark_for_resend(self: *Connection, entry: *Outgoing) void {
        entry.fast_resend_pending = false;
        if (entry.transmissions == 0 or entry.acknowledged or entry.resend) return;
        self.release_flight(entry);
        entry.resend = true;
    }

    fn release_flight(self: *Connection, entry: *const Outgoing) void {
        const cost_bytes: u32 = @max(entry.length, 1);
        std.debug.assert(entry.transmissions != 0 and !entry.acknowledged);
        std.debug.assert(self.in_flight_bytes >= cost_bytes);
        self.in_flight_bytes -= cost_bytes;
    }

    fn emit(self: *Connection, index: ?SlotIndex, now_us: u64, probe: bool) ![]const u8 {
        const entry: ?*Outgoing = if (index) |value| &self.workspace.outgoing[value] else null;
        var sack: [IncomingSlots.sack_bytes_max]u8 = undefined;
        const sack_view = if (entry == null) &sack else sack[0..sack_piggyback_bytes];
        const sack_bytes = self.selective_ack(sack_view);
        const message: packet.Packet = .{
            .kind = if (entry) |value| value.kind else .state,
            .connection_id = if (entry) |value|
                (if (value.kind == .syn) self.receive_id else self.send_id)
            else
                self.send_id,
            .timestamp_us = @truncate(now_us),
            .timestamp_difference_us = self.reply_delay_us,
            .window_size = self.window(),
            .seq_nr = if (entry) |value| value.seq_nr else self.control_sequence(),
            .ack_nr = self.outgoing_ack(if (entry) |value| value.kind else .state),
            .payload = if (entry) |value| self.outgoing_payload(value)[0..value.length] else &.{},
            .sack = sack_bytes,
        };
        const bytes = try packet.encode(message, &self.workspace.datagram);
        self.output_length = @intCast(bytes.len);
        self.output_slot = index;
        self.output_probe = probe;
        return bytes;
    }

    fn outgoing_ack(self: *const Connection, kind: packet.Kind) u16 {
        if (self.defer_fin_ack and self.remote_fin and !self.fin_acknowledged and kind != .fin)
            return self.receive_ack -% 1;
        return self.receive_ack;
    }

    pub fn control_sequence(self: *Connection) u16 {
        if (self.synack_sequence) |sequence| return sequence;
        for (0..self.send_count) |offset| {
            const entry = self.outgoing(offset);
            if (entry.transmissions == 0) return entry.seq_nr;
        }
        return if (self.fin_queued) self.send_next -% 1 else self.send_next;
    }

    fn window(self: *const Connection) u32 {
        return self.receive_window.advertised(self.read_length + self.reorder_bytes);
    }

    fn selective_ack(self: *const Connection, output: []u8) []const u8 {
        return self.incoming_slots.selective_ack(@truncate(self.receive_ack +% 2), output);
    }

    fn acknowledge(self: *Connection, incoming: packet.Packet, now_us: u64) !void {
        const count = incoming.ack_nr -% (self.send_base -% 1);
        const valid = count <= self.send_count;
        if (valid) {
            for (0..count) |offset| {
                if (self.outgoing(offset).transmissions == 0) return;
            }
        } else if ((self.send_base -% 1) -% incoming.ack_nr > 3) {
            return;
        }
        const window_limited = self.in_flight() >= self.congestion.window_bytes / 2;
        var progressed = false;
        if (valid) for (0..count) |offset| {
            const acknowledged = try self.mark_ack(
                self.outgoing(offset),
                incoming,
                now_us,
                window_limited,
            );
            progressed = acknowledged or progressed;
        };
        for (0..self.send_count) |offset| {
            const entry = self.outgoing(offset);
            const bit = entry.seq_nr -% (incoming.ack_nr +% 2);
            if (bit >= incoming.sack.len * 8 or entry.transmissions == 0) continue;
            if (incoming.sack[bit / 8] & (@as(u8, 1) << @intCast(bit % 8)) != 0) {
                progressed = try self.mark_ack(entry, incoming, now_us, window_limited) or
                    progressed;
            }
        }
        if (progressed) {
            self.timeout_rounds = 0;
            self.delivery_progress_us = now_us;
        }
        if (progressed or incoming.window_size != self.remote_window) {
            self.duplicate_acks = 0;
        } else if (incoming.kind == .state and incoming.ack_nr == self.send_base -% 1) {
            self.duplicate_acks +|= 1;
        }
        try self.fast_resend(now_us);
        while (self.send_count != 0 and self.outgoing(0).acknowledged) {
            self.send_base +%= 1;
            self.send_count -= 1;
        }
    }

    fn mark_ack(
        self: *Connection,
        entry: *Outgoing,
        incoming: packet.Packet,
        now_us: u64,
        window_limited: bool,
    ) !bool {
        if (entry.acknowledged) return false;
        _ = try self.path_mtu.acknowledged(entry.seq_nr, now_us);
        if (!entry.resend) self.release_flight(entry);
        entry.acknowledged = true;
        self.workspace.outgoing_buffers.release(entry.buffer);
        entry.resend = false;
        entry.fast_resend_pending = false;
        if (entry.kind == .fin) self.fin_acknowledged = true;
        self.settle_pacing(now_us);
        if (entry.transmissions == 1) self.receive_window.measured(now_us - entry.sent_at_us);
        try self.congestion.acked(.{
            .now_us = now_us,
            .bytes = @max(entry.length, 1),
            .rtt_us = if (entry.transmissions == 1) now_us - entry.sent_at_us else null,
            .delay_us = incoming.timestamp_difference_us,
            .window_limited = window_limited,
        });
        return true;
    }

    fn fast_resend(self: *Connection, now_us: u64) !void {
        var later: u16 = 0;
        for (0..self.send_count) |offset| {
            if (self.outgoing(offset).acknowledged) later += 1;
        }
        for (0..self.send_count) |offset| {
            const entry = self.outgoing(offset);
            if (entry.acknowledged) {
                later -= 1;
                continue;
            }
            if (entry.transmissions == 0 or entry.resend or entry.fast_retransmitted) continue;
            if (later >= 3 or (offset == 0 and self.duplicate_acks >= 3)) {
                self.mark_for_resend(entry);
                entry.fast_retransmitted = true;
                entry.fast_resend_pending = true;
                self.settle_pacing(now_us);
                if (!try self.path_mtu.failed(entry.seq_nr, now_us))
                    try self.congestion.lost(now_us, false);
                self.duplicate_acks = 0;
            }
        }
    }

    fn require_ack(self: *Connection) void {
        self.ack_due = true;
        self.ack_deadline_us = null;
    }

    fn hold_ack(self: *Connection, incoming: packet.Packet, now_us: u64) bool {
        if (self.ack_delay_us == 0 or self.ack_due or self.remote_fin) return false;
        if (incoming.kind != .data or incoming.payload.len < ack_held_payload_bytes_min)
            return false;
        if (incoming.seq_nr != self.receive_ack +% 1 or self.incoming_slots.count != 0)
            return false;
        if (self.window() < self.receive_window.limit_bytes / 2) return false;
        self.ack_held_packets += 1;
        if (self.ack_held_packets >= ack_held_packets_max) return false;
        if (self.ack_deadline_us == null) self.ack_deadline_us = now_us +| self.ack_delay_us;
        return true;
    }

    fn receive(self: *Connection, incoming: packet.Packet, now_us: u64) void {
        if (!self.hold_ack(incoming, now_us)) self.require_ack();
        if (self.remote_fin) return;
        const distance = incoming.seq_nr -% (self.receive_ack +% 1);
        if (distance >= slots_max) return;
        const slot: ReceiveIndex = @truncate(incoming.seq_nr);
        if (self.incoming_active(slot)) return;
        const free_bytes = receive_bytes_max - self.read_length - self.reorder_bytes;
        if (incoming.payload.len > free_bytes) return;
        if (distance != 0 and incoming.payload.len != 0 and
            free_bytes - incoming.payload.len < packet.packet_bytes_max - packet.header_bytes)
            return;
        self.receive_window.received(now_us, @intCast(incoming.payload.len));
        if (distance == 0) {
            self.append(incoming.payload, incoming.kind == .fin);
            return self.promote();
        }
        const entry = &self.workspace.incoming[slot];
        entry.buffer = self.workspace.incoming_buffers.take();
        const buffer = &self.workspace.incoming_bytes[entry.buffer];
        @memcpy(buffer[0..incoming.payload.len], incoming.payload);
        entry.length = @intCast(incoming.payload.len);
        entry.seq_nr = incoming.seq_nr;
        entry.fin = incoming.kind == .fin;
        self.incoming_slots.insert(slot);
        self.reorder_bytes += entry.length;
        self.promote();
    }

    fn promote(self: *Connection) void {
        while (self.incoming_slots.count != 0) {
            const slot: ReceiveIndex = @truncate(self.receive_ack +% 1);
            if (!self.incoming_active(slot)) break;
            const entry = &self.workspace.incoming[slot];
            if (entry.length > receive_bytes_max - self.read_length) break;
            std.debug.assert(entry.seq_nr == self.receive_ack +% 1);
            std.debug.assert(self.reorder_bytes >= entry.length);
            self.reorder_bytes -= entry.length;
            self.incoming_slots.remove(slot);
            const buffer = &self.workspace.incoming_bytes[entry.buffer];
            self.append(buffer[0..entry.length], entry.fin);
            self.workspace.incoming_buffers.release(entry.buffer);
        }
        self.update_state();
    }

    fn append(self: *Connection, payload: []const u8, fin: bool) void {
        std.debug.assert(payload.len <= receive_bytes_max - self.read_length);
        const start = (self.read_start + self.read_length) % receive_bytes_max;
        const first = @min(payload.len, receive_bytes_max - start);
        @memcpy(self.workspace.application[start..][0..first], payload[0..first]);
        @memcpy(self.workspace.application[0 .. payload.len - first], payload[first..]);
        self.read_length += @intCast(payload.len);
        self.receive_ack +%= 1;
        if (!fin) return;
        self.remote_fin = true;
        self.reorder_bytes = 0;
        self.incoming_slots = .{};
    }

    fn update_state(self: *Connection) void {
        if (self.remote_fin and self.outbound_finished()) {
            self.state = .closed;
        } else if (self.finish_requested) {
            self.state = .closing;
        }
    }
};

fn connecting_congestion(options: Options) congestion.Controller {
    var controller = tuned_congestion(options);
    controller.rto_us = options.tuning.connect_timeout_us;
    return controller;
}

fn tuned_congestion(options: Options) congestion.Controller {
    var controller: congestion.Controller = .init(options.now_us);
    controller.tuning = options.tuning.congestion;
    return controller;
}

fn timestamp_delay(now_us: u64, remote_us: u32) u32 {
    if (remote_us == 0) return 0;
    return @as(u32, @truncate(now_us)) -% remote_us;
}

const fuzz_window_bytes = 128 * 1024;

const TestPair = struct {
    client: Connection,
    server: Connection,
    now_us: u64 = 10000,

    fn init() !TestPair {
        const client_workspace = try std.testing.allocator.create(Workspace);
        errdefer std.testing.allocator.destroy(client_workspace);
        const server_workspace = try std.testing.allocator.create(Workspace);
        errdefer std.testing.allocator.destroy(server_workspace);
        var client = try Connection.start_client(client_workspace, .{
            .connection_id = 65535,
            .seq_nr = 65534,
            .now_us = 0,
        });
        const syn = (try client.poll(0)) orelse return error.TestUnexpectedResult;
        try client.sent(0);
        var server = try Connection.accept(server_workspace, syn, .{
            .seq_nr = 65535,
            .now_us = 1000,
        });
        const ack = (try server.poll(1000)) orelse return error.TestUnexpectedResult;
        try server.sent(1000);
        try client.ingest(ack, 2000);
        client.receive_window.limit_bytes = receive_bytes_max;
        server.receive_window.limit_bytes = receive_bytes_max;
        client.remote_window = receive_bytes_max;
        server.remote_window = receive_bytes_max;
        return .{ .client = client, .server = server };
    }

    fn narrow(self: *TestPair, window_bytes: u32) void {
        self.client.receive_window.limit_bytes = window_bytes;
        self.server.receive_window.limit_bytes = window_bytes;
        self.client.remote_window = window_bytes;
        self.server.remote_window = window_bytes;
    }

    fn deinit(self: *TestPair) void {
        std.testing.allocator.destroy(self.client.workspace);
        std.testing.allocator.destroy(self.server.workspace);
    }

    fn move(self: *TestPair, from: *Connection, to: *Connection) !bool {
        self.now_us += 1000;
        const bytes = (try from.poll(self.now_us)) orelse return false;
        try expect_packet_caches(from);
        try from.sent(self.now_us);
        try expect_packet_caches(from);
        self.now_us += 1000;
        try to.ingest(bytes, self.now_us);
        try expect_packet_caches(to);
        return true;
    }

    fn fill(self: *TestPair, source: []const u8) !void {
        var written: usize = 0;
        for (0..4096) |_| {
            written += try self.client.write(source[written..], self.now_us);
            try self.cycle();
            if (written == source.len and self.client.send_count == 0) return;
        }
        return error.TestUnexpectedResult;
    }

    fn cycle(self: *TestPair) !void {
        for (0..slots_max) |_| {
            const first = try self.move(&self.client, &self.server);
            const second = try self.move(&self.server, &self.client);
            if (!first and !second) break;
        }
        self.now_us += 10000;
    }
};

test "uTP connection: path MTU growth preserves a verified megabyte through bounded queues" {
    var pair = try TestPair.init();
    defer pair.deinit();
    pair.client.path_mtu = .init(.{ .enabled = true, .now_us = pair.now_us });
    pair.client.congestion.window_bytes = congestion.window_bytes_max;
    const source = try std.testing.allocator.alloc(u8, 1024 * 1024);
    defer std.testing.allocator.free(source);
    for (source, 0..) |*byte, index| byte.* = @truncate(index * 37 + index / 101);
    var output: [8192]u8 = undefined;
    var accepted: usize = 0;
    var received: usize = 0;
    for (0..1024) |_| {
        accepted += try pair.client.write(source[accepted..], pair.now_us);
        try pair.cycle();
        for (0..8) |_| {
            const count = try pair.server.read(&output);
            try std.testing.expect(received + count <= source.len);
            try std.testing.expectEqualSlices(u8, source[received..][0..count], output[0..count]);
            received += count;
            if (count == 0) break;
        }
        if (pair.server.ack_due) try std.testing.expect(try pair.move(&pair.server, &pair.client));
        if (received == source.len and pair.client.send_count == 0) break;
    }
    try std.testing.expectEqual(source.len, accepted);
    try std.testing.expectEqual(source.len, received);
    for (0..16) |_| {
        if (pair.client.path_mtu.floor_payload_bytes == path_mtu_module.payload_bytes_max) break;
        const probe_tail = source[0..path_mtu_module.payload_bytes_max];
        try std.testing.expectEqual(probe_tail.len, try pair.client.write(probe_tail, pair.now_us));
        try pair.cycle();
        try std.testing.expectEqual(probe_tail.len, try pair.server.read(&output));
        try std.testing.expectEqualSlices(u8, probe_tail, output[0..probe_tail.len]);
        if (pair.server.ack_due) try std.testing.expect(try pair.move(&pair.server, &pair.client));
    }
    try std.testing.expectEqual(
        path_mtu_module.payload_bytes_max,
        pair.client.path_mtu.floor_payload_bytes,
    );
}

test "uTP connection: lost large path probe retries unchanged below its congestion window" {
    var pair = try TestPair.init();
    defer pair.deinit();
    pair.client.path_mtu = .init(.{ .enabled = true, .now_us = pair.now_us });
    pair.client.path_mtu.floor_payload_bytes = path_mtu_module.payload_bytes_max;
    pair.client.path_mtu.ceiling_payload_bytes = path_mtu_module.payload_bytes_max;
    pair.client.congestion.window_bytes = 4 * path_mtu_module.payload_bytes_max;
    const source: [payload_bytes_max]u8 = @splat(0x71);
    try std.testing.expectEqual(source.len, try pair.client.write(&source, pair.now_us));
    const first = try packet.decode((try pair.client.poll(pair.now_us)).?);
    const sequence = first.seq_nr;
    try std.testing.expect(pair.client.output_path_probe());
    try pair.client.sent(pair.now_us);
    pair.now_us += pair.client.congestion.rto_us + 1;
    pair.client.congestion.window_bytes = payload_bytes_default;
    const retry = (try pair.client.poll(pair.now_us)) orelse return error.TestRetryBlocked;
    const message = try packet.decode(retry);
    try std.testing.expectEqual(sequence, message.seq_nr);
    try std.testing.expectEqualSlices(u8, &source, message.payload);
    try std.testing.expect(!pair.client.output_path_probe());
    try std.testing.expectEqual(
        path_mtu_module.payload_bytes_min,
        pair.client.path_mtu.floor_payload_bytes,
    );
    try pair.client.sent(pair.now_us);
    try pair.server.ingest(retry, pair.now_us);
    try std.testing.expect(try pair.move(&pair.server, &pair.client));
    var output: [source.len]u8 = undefined;
    try std.testing.expectEqual(source.len, try pair.server.read(&output));
    try std.testing.expectEqualSlices(u8, &source, &output);
    try std.testing.expectEqual(@as(u8, 0), pair.client.send_count);
}

test "uTP connection: rejected local path probe preserves prepared bytes and sequence" {
    var pair = try TestPair.init();
    defer pair.deinit();
    pair.client.path_mtu = .init(.{ .enabled = true, .now_us = pair.now_us });
    pair.client.congestion.window_bytes = congestion.window_bytes_max;
    const source: [2000]u8 = @splat(0x82);
    _ = try pair.client.write(&source, pair.now_us);
    const first = (try pair.client.poll(pair.now_us)).?;
    var saved: [packet.packet_bytes_max]u8 = undefined;
    @memcpy(saved[0..first.len], first);
    const length = first.len;
    try std.testing.expect(pair.client.output_path_probe());
    try std.testing.expect(try pair.client.reject_path_probe(pair.now_us));
    try std.testing.expect(!pair.client.output_path_probe());
    try std.testing.expect(!try pair.client.reject_path_probe(pair.now_us));
    try std.testing.expectEqualSlices(u8, saved[0..length], (try pair.client.poll(pair.now_us)).?);
    try pair.client.sent(pair.now_us);
}

test "uTP connection: selective ACK path probe loss retains the ordinary congestion window" {
    var pair = try TestPair.init();
    defer pair.deinit();
    pair.client.path_mtu = .init(.{ .enabled = true, .now_us = pair.now_us });
    pair.client.congestion.window_bytes = congestion.window_bytes_max;
    const source: [4000]u8 = @splat(0xa4);
    _ = try pair.client.write(&source, pair.now_us);
    const first = try packet.decode((try pair.client.poll(pair.now_us)).?);
    const sequence = first.seq_nr;
    const length = first.payload.len;
    try std.testing.expect(pair.client.output_path_probe());
    try pair.client.sent(pair.now_us);
    for (0..3) |_| {
        try std.testing.expect(try pair.move(&pair.client, &pair.server));
        try std.testing.expect(try pair.move(&pair.server, &pair.client));
    }
    try std.testing.expect(pair.client.outgoing(0).resend);
    try std.testing.expectEqual(congestion.window_bytes_max, pair.client.congestion.window_bytes);
    try std.testing.expectEqual(@as(u32, 0), pair.client.congestion.losses);
    const retry = try packet.decode((try pair.client.poll(pair.now_us)).?);
    try std.testing.expectEqual(sequence, retry.seq_nr);
    try std.testing.expectEqual(length, retry.payload.len);
    try std.testing.expectEqualSlices(u8, source[0..length], retry.payload);
    try std.testing.expect(!pair.client.output_path_probe());
}

test "uTP connection: only newly acknowledged data advances delivery progress" {
    var pair = try TestPair.init();
    defer pair.deinit();
    const idle_us = pair.client.delivery_progress_us;
    try std.testing.expectEqual(@as(usize, 4), try pair.client.write("data", pair.now_us));
    try std.testing.expect(try pair.move(&pair.client, &pair.server));
    try std.testing.expectEqual(idle_us, pair.client.delivery_progress_us);
    pair.now_us += 100000;
    const ack = (try pair.server.poll(pair.now_us)) orelse return error.TestUnexpectedResult;
    try pair.server.sent(pair.now_us);
    try pair.client.ingest(ack, pair.now_us);
    const delivered_us = pair.now_us;
    try std.testing.expectEqual(delivered_us, pair.client.delivery_progress_us);
    try pair.client.ingest(ack, pair.now_us + 5000);
    try std.testing.expectEqual(delivered_us, pair.client.delivery_progress_us);
}

test "uTP connection: libutp handshake IDs sequence rollover bidirectional data and FIN" {
    var pair = try TestPair.init();
    defer pair.deinit();
    try std.testing.expectEqual(@as(u16, 65535), pair.client.receive_id);
    try std.testing.expectEqual(@as(u16, 0), pair.client.send_id);
    try std.testing.expectEqual(@as(u16, 0), pair.server.receive_id);
    try std.testing.expectEqual(@as(u16, 65535), pair.server.send_id);
    try std.testing.expectEqual(@as(u16, 65534), pair.client.receive_ack);
    try std.testing.expectEqual(@as(usize, 3), try pair.client.write("abc", pair.now_us));
    try std.testing.expectEqual(@as(usize, 5), try pair.server.write("12345", pair.now_us));
    try pair.cycle();
    var output: [32]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 3), try pair.server.read(&output));
    try std.testing.expectEqualSlices(u8, "abc", output[0..3]);
    try std.testing.expectEqual(@as(usize, 5), try pair.client.read(&output));
    try std.testing.expectEqualSlices(u8, "12345", output[0..5]);
    try pair.client.finish(pair.now_us);
    try pair.server.finish(pair.now_us);
    try pair.cycle();
    try std.testing.expect(pair.client.outbound_finished() and pair.server.outbound_finished());
    try std.testing.expect(pair.client.eof() and pair.server.eof());
    try std.testing.expectEqual(State.closed, pair.client.state);
    try std.testing.expectEqual(State.closed, pair.server.state);
    try std.testing.expect(@sizeOf(Workspace) + @sizeOf(Connection) <= 6 * 1024 * 1024);
}

fn deliver_data(pair: *TestPair) !void {
    const bytes = (try pair.client.poll(pair.now_us)) orelse return error.TestUnexpectedResult;
    try pair.client.sent(pair.now_us);
    try pair.server.ingest(bytes, pair.now_us);
}

fn held_ack_pair(source: []const u8) !TestPair {
    var pair = try TestPair.init();
    errdefer pair.deinit();
    pair.client.congestion.window_bytes = congestion.window_bytes_max;
    pair.server.ack_delay_us = 500;
    try std.testing.expectEqual(source.len, try pair.client.write(source, pair.now_us));
    return pair;
}

test "uTP connection: ordered full packets share one ACK until the count or the delay" {
    const source: [(ack_held_packets_max + 2) * payload_bytes_default]u8 = @splat(0x3c);
    var pair = try held_ack_pair(&source);
    defer pair.deinit();
    const server = &pair.server;
    for (1..ack_held_packets_max) |_| {
        try deliver_data(&pair);
        try std.testing.expectEqual(@as(?[]const u8, null), try server.poll(pair.now_us));
    }
    try deliver_data(&pair);
    const counted = try packet.decode((try server.poll(pair.now_us)).?);
    try std.testing.expectEqual(packet.Kind.state, counted.kind);
    try std.testing.expectEqual(server.receive_ack, counted.ack_nr);
    try server.sent(pair.now_us);
    try deliver_data(&pair);
    const start_us = pair.now_us;
    try std.testing.expectEqual(
        start_us + 500,
        try server.wait_deadline(start_us, start_us + 100000),
    );
    try std.testing.expectEqual(@as(?[]const u8, null), try server.poll(start_us + 499));
    const delayed = try packet.decode((try server.poll(start_us + 500)).?);
    try std.testing.expectEqual(server.receive_ack, delayed.ack_nr);
    try server.sent(start_us + 500);
    try std.testing.expectEqual(@as(?[]const u8, null), try server.poll(start_us + 2000));
}

test "uTP connection: a held ACK leaves at once on a gap or with outgoing DATA" {
    const source: [4 * payload_bytes_default]u8 = @splat(0x5d);
    var pair = try held_ack_pair(&source);
    defer pair.deinit();
    const server = &pair.server;
    try deliver_data(&pair);
    _ = try server.write("request", pair.now_us);
    const reply = try packet.decode((try server.poll(pair.now_us)).?);
    try std.testing.expectEqual(packet.Kind.data, reply.kind);
    try std.testing.expectEqual(server.receive_ack, reply.ack_nr);
    try server.sent(pair.now_us);
    try std.testing.expectEqual(@as(?u64, null), server.ack_deadline_us);
    try deliver_data(&pair);
    try std.testing.expectEqual(@as(?[]const u8, null), try server.poll(pair.now_us));
    _ = (try pair.client.poll(pair.now_us)).?;
    try pair.client.sent(pair.now_us);
    try deliver_data(&pair);
    const gap = try packet.decode((try server.poll(pair.now_us)).?);
    try std.testing.expectEqual(packet.Kind.state, gap.kind);
    try std.testing.expect(gap.sack.len >= 4);
    try server.sent(pair.now_us);
}

test "uTP connection: piggyback DATA acknowledges requests without a redundant STATE" {
    var pair = try TestPair.init();
    defer pair.deinit();
    _ = try pair.client.write("request", pair.now_us);
    try std.testing.expect(try pair.move(&pair.client, &pair.server));
    const request_sequence = pair.server.receive_ack;
    _ = try pair.server.write("reply", pair.now_us);
    const bytes = (try pair.server.poll(pair.now_us)).?;
    const reply = try packet.decode(bytes);
    try std.testing.expectEqual(packet.Kind.data, reply.kind);
    try std.testing.expectEqual(request_sequence, reply.ack_nr);
    try pair.server.sent(pair.now_us);
    try pair.client.ingest(bytes, pair.now_us);
    try std.testing.expectEqual(@as(u8, 0), pair.client.send_count);
    try std.testing.expectEqual(@as(?[]const u8, null), try pair.server.poll(pair.now_us));
    var output: [7]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 7), try pair.server.read(&output));
    try std.testing.expectEqualStrings("request", &output);
    try std.testing.expectEqual(@as(usize, 5), try pair.client.read(&output));
    try std.testing.expectEqualStrings("reply", output[0..5]);
    try pair.cycle();
    try std.testing.expectEqual(@as(u8, 0), pair.server.send_count);
}

test "uTP connection: piggyback blocked DATA immediately falls back to STATE" {
    var pair = try TestPair.init();
    defer pair.deinit();
    _ = try pair.client.write("request", pair.now_us);
    try std.testing.expect(try pair.move(&pair.client, &pair.server));
    _ = try pair.server.write("reply", pair.now_us);
    pair.server.remote_window = 0;
    const bytes = (try pair.server.poll(pair.now_us)).?;
    const ack = try packet.decode(bytes);
    try std.testing.expectEqual(packet.Kind.state, ack.kind);
    try std.testing.expectEqual(pair.server.receive_ack, ack.ack_nr);
    try pair.server.sent(pair.now_us);
    try pair.client.ingest(bytes, pair.now_us);
    try std.testing.expectEqual(@as(u8, 0), pair.client.send_count);
    try std.testing.expectEqual(@as(?[]const u8, null), try pair.server.poll(pair.now_us));
    try std.testing.expectEqual(@as(u8, 0), pair.server.outgoing(0).transmissions);
}

test "uTP connection: piggyback preserves STATE handshake before queued application DATA" {
    var pair = try TestPair.init();
    defer pair.deinit();
    try std.testing.expect(pair.server.synack_sequence != null);
    pair.server.ack_due = true;
    _ = try pair.server.write("early reply", pair.now_us);
    const bytes = (try pair.server.poll(pair.now_us)).?;
    try std.testing.expectEqual(packet.Kind.state, (try packet.decode(bytes)).kind);
    try pair.server.sent(pair.now_us);
    const reply = (try pair.server.poll(pair.now_us)).?;
    try std.testing.expectEqual(packet.Kind.data, (try packet.decode(reply)).kind);
}

test "uTP connection: piggyback DATA carries SACK while a request packet is missing" {
    var pair = try TestPair.init();
    defer pair.deinit();
    const source: [2 * payload_bytes_default]u8 = @splat(71);
    _ = try pair.client.write(&source, pair.now_us);
    var held: [1500]u8 = undefined;
    const first = (try pair.client.poll(pair.now_us)).?;
    const held_length = first.len;
    @memcpy(held[0..held_length], first);
    try pair.client.sent(pair.now_us);
    try std.testing.expect(try pair.move(&pair.client, &pair.server));
    _ = try pair.server.write("reply", pair.now_us);
    const bytes = (try pair.server.poll(pair.now_us)).?;
    const reply = try packet.decode(bytes);
    try std.testing.expectEqual(packet.Kind.data, reply.kind);
    try std.testing.expect(reply.sack.len >= 4);
    try std.testing.expectEqual(@as(u8, 1), reply.sack[0] & 1);
    try pair.server.sent(pair.now_us);
    try pair.client.ingest(bytes, pair.now_us);
    try std.testing.expect(pair.client.outgoing(1).acknowledged);
    try std.testing.expect(!pair.client.outgoing(0).acknowledged);
    try pair.server.ingest(held[0..held_length], pair.now_us);
    try pair.cycle();
    var output: [source.len]u8 = undefined;
    try std.testing.expectEqual(source.len, try pair.server.read(&output));
    try std.testing.expectEqualSlices(u8, &source, &output);
}

test "uTP connection: borrowed datagrams backpressure malformed packets reset and clock errors" {
    var pair = try TestPair.init();
    defer pair.deinit();
    var input: [payload_bytes_default * send_slots_max + 1]u8 = @splat(7);
    try std.testing.expectEqual(input.len - 1, try pair.client.write(&input, pair.now_us));
    try std.testing.expectEqual(@as(usize, 0), try pair.client.write("x", pair.now_us));
    const bytes = (try pair.client.poll(pair.now_us)) orelse return error.TestUnexpectedResult;
    var copy: [1500]u8 = undefined;
    @memcpy(copy[0..bytes.len], bytes);
    try std.testing.expectError(error.EngineBusy, pair.client.write("x", pair.now_us));
    try std.testing.expectError(error.EngineBusy, pair.client.ingest("invalid", pair.now_us));
    const borrowed = (try pair.client.poll(pair.now_us)).?;
    try std.testing.expectEqualSlices(u8, copy[0..bytes.len], borrowed);
    try pair.client.sent(pair.now_us);
    try std.testing.expectError(error.TruncatedPacket, pair.server.ingest("a", pair.now_us));
    var reset = try packet.decode(copy[0..bytes.len]);
    reset.kind = .reset;
    reset.payload = &.{};
    const encoded = try packet.encode(reset, &copy);
    try std.testing.expectError(error.ConnectionReset, pair.server.ingest(encoded, pair.now_us));
    try std.testing.expectError(error.ConnectionReset, pair.server.tick(pair.now_us));
    try std.testing.expectError(error.ClockWentBackwards, pair.client.tick(0));
    try std.testing.expectEqual(State.failed, pair.client.state);
}

fn test_control(kind: packet.Kind, connection_id: u16, ack_nr: u16, output: []u8) ![]const u8 {
    return packet.encode(.{
        .kind = kind,
        .connection_id = connection_id,
        .timestamp_us = 0,
        .timestamp_difference_us = 0,
        .window_size = 65536,
        .seq_nr = 7,
        .ack_nr = ack_nr,
    }, output);
}

test "uTP connection: resets outside the sent window are ignored and in-window resets fail" {
    var pair = try TestPair.init();
    defer pair.deinit();
    _ = try pair.client.write("abc", pair.now_us);
    try std.testing.expect(try pair.move(&pair.client, &pair.server));
    var bytes: [packet.header_bytes]u8 = undefined;
    const receive_id = pair.client.receive_id;
    const forged = try test_control(.reset, receive_id, pair.client.send_base -% 1000, &bytes);
    try pair.client.ingest(forged, pair.now_us);
    try std.testing.expectEqual(State.connected, pair.client.state);
    try std.testing.expect(try pair.move(&pair.server, &pair.client));
    try std.testing.expectEqual(@as(u16, 0), pair.client.send_count);
    const reset = try test_control(.reset, receive_id, pair.client.send_next, &bytes);
    try std.testing.expectError(error.ConnectionReset, pair.client.ingest(reset, pair.now_us));
    try std.testing.expectEqual(State.failed, pair.client.state);
}

test "uTP connection: a reset that only leaves our FIN unconfirmed closes cleanly" {
    for ([_]bool{ false, true }) |data_pending| {
        var pair = try TestPair.init();
        defer pair.deinit();
        try pair.client.finish(pair.now_us);
        try std.testing.expect(try pair.move(&pair.client, &pair.server));
        try std.testing.expect(pair.server.remote_fin);
        if (data_pending) _ = try pair.server.write("tail", pair.now_us);
        try pair.server.finish(pair.now_us);
        while (try pair.server.poll(pair.now_us)) |_| try pair.server.sent(pair.now_us);
        try std.testing.expectEqual(State.closing, pair.server.state);
        var bytes: [packet.header_bytes]u8 = undefined;
        const acknowledged = pair.server.send_base -% 1;
        const reset = try test_control(.reset, pair.server.receive_id, acknowledged, &bytes);
        if (data_pending) {
            const outcome = pair.server.ingest(reset, pair.now_us);
            try std.testing.expectError(error.ConnectionReset, outcome);
            continue;
        }
        try pair.server.ingest(reset, pair.now_us);
        try std.testing.expectEqual(State.closed, pair.server.state);
        try std.testing.expectEqual(@as(u16, 0), pair.server.send_count);
    }
}

test "uTP connection: a reset that confirms our FIN releases it from the bytes in flight" {
    for ([_]bool{ false, true }) |fin_expired| {
        var pair = try TestPair.init();
        defer pair.deinit();
        try pair.client.finish(pair.now_us);
        try std.testing.expect(try pair.move(&pair.client, &pair.server));
        try pair.server.finish(pair.now_us);
        while (try pair.server.poll(pair.now_us)) |_| try pair.server.sent(pair.now_us);
        try std.testing.expectEqual(@as(u32, 1), pair.server.in_flight());
        if (fin_expired) {
            pair.now_us += pair.server.congestion.rto_us + 1;
            try pair.server.tick(pair.now_us);
            try std.testing.expect(pair.server.outgoing(0).resend);
        }
        var bytes: [packet.header_bytes]u8 = undefined;
        const acknowledged = pair.server.send_base -% 1;
        const reset = try test_control(.reset, pair.server.receive_id, acknowledged, &bytes);
        try pair.server.ingest(reset, pair.now_us);
        try std.testing.expectEqual(State.closed, pair.server.state);
        try std.testing.expectEqual(@as(u32, 0), pair.server.in_flight());
        try expect_packet_caches(&pair.server);
        const buffers = &pair.server.workspace.outgoing_buffers;
        try std.testing.expectEqual(buffers.fresh, buffers.free_len);
    }
}

test "uTP connection: a reset read with the peer FIN closes cleanly and keeps received data" {
    for ([_]bool{ false, true }) |fin_unsent| {
        var pair = try TestPair.init();
        defer pair.deinit();
        _ = try pair.client.write("tail", pair.now_us);
        try pair.client.finish(pair.now_us);
        for (0..2) |_| try std.testing.expect(try pair.move(&pair.client, &pair.server));
        try std.testing.expect(pair.server.remote_fin);
        if (fin_unsent) try pair.server.finish(pair.now_us);
        try std.testing.expectEqual(@intFromBool(fin_unsent), pair.server.send_count);
        var bytes: [packet.header_bytes]u8 = undefined;
        const acknowledged = pair.server.send_base -% 1;
        const reset = try test_control(.reset, pair.server.receive_id, acknowledged, &bytes);
        for (0..2) |_| try pair.server.ingest(reset, pair.now_us);
        try expect_packet_caches(&pair.server);
        try std.testing.expectEqual(State.closed, pair.server.state);
        var output: [8]u8 = undefined;
        try std.testing.expectEqualStrings("tail", output[0..try pair.server.read(&output)]);
        try std.testing.expect(pair.server.eof());
        try std.testing.expectError(error.ConnectionClosed, pair.server.write("x", pair.now_us));
        try pair.server.finish(pair.now_us);
        try std.testing.expect(pair.server.close_confirmed());
        try std.testing.expectEqual(@as(u32, 0), pair.server.in_flight());
    }
}

test "uTP connection: a reset before the peer FIN or with unconfirmed data stays an error" {
    for ([_]enum { no_fin, fin_after_gap, unconfirmed }{
        .no_fin,
        .fin_after_gap,
        .unconfirmed,
    }) |case| {
        var pair = try TestPair.init();
        defer pair.deinit();
        _ = try pair.client.write("request", pair.now_us);
        if (case != .no_fin) try pair.client.finish(pair.now_us);
        if (case == .fin_after_gap) {
            _ = (try pair.client.poll(pair.now_us)) orelse return error.TestUnexpectedResult;
            try pair.client.sent(pair.now_us);
        }
        while (try pair.move(&pair.client, &pair.server)) {}
        const fin_waits = pair.server.incoming_slots.count != 0;
        try std.testing.expectEqual(case == .fin_after_gap, fin_waits);
        try std.testing.expectEqual(case == .unconfirmed, pair.server.remote_fin);
        if (case == .unconfirmed) _ = try pair.server.write("answer", pair.now_us);
        var bytes: [packet.header_bytes]u8 = undefined;
        const acknowledged = pair.server.send_base -% 1;
        const reset = try test_control(.reset, pair.server.receive_id, acknowledged, &bytes);
        const outcome = pair.server.ingest(reset, pair.now_us);
        try std.testing.expectError(error.ConnectionReset, outcome);
        try std.testing.expectEqual(State.failed, pair.server.state);
    }
}

test "uTP connection: a stale handshake ACK is ignored until the SYN is acknowledged" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var client = try Connection.start_client(workspace, .{
        .connection_id = 100,
        .seq_nr = 500,
        .now_us = 0,
    });
    _ = (try client.poll(0)) orelse return error.TestUnexpectedResult;
    try client.sent(0);
    var bytes: [packet.header_bytes]u8 = undefined;
    try client.ingest(try test_control(.state, 100, 499, &bytes), 10);
    try std.testing.expectEqual(State.syn_sent, client.state);
    try client.ingest(try test_control(.state, 100, 500, &bytes), 20);
    try std.testing.expectEqual(State.connected, client.state);
}

test "uTP connection: bidirectional piggyback loss reorder and FIN retain exact streams fuzz" {
    try std.testing.fuzz({}, fuzz_duplex, .{});
}

test "uTP connection: duplex single-byte readers recover losses and drain before EOF" {
    try test_duplex(.{
        .client_length = 8192,
        .server_length = 8192,
        .batch_max = 8,
        .quantum = 1,
        .client_drop_at = 7,
        .server_drop_at = 13,
        .client_reorder_at = 2,
        .server_reorder_at = 3,
    });
}

const DuplexOptions = struct {
    client_length: usize,
    server_length: usize,
    batch_max: usize,
    quantum: usize,
    client_drop_at: usize,
    server_drop_at: usize,
    client_reorder_at: usize,
    server_reorder_at: usize,
    enable_path_mtu: bool = false,
};

const DuplexDirection = struct {
    ordinal: usize = 0,
    drop_at: usize,
    reorder_at: usize,
};

fn fuzz_duplex(_: void, smith: *std.testing.Smith) !void {
    const options: DuplexOptions = .{
        .client_length = 1 + smith.index(8192),
        .server_length = 1 + smith.index(8192),
        .batch_max = 1 + smith.index(8),
        .quantum = 1 + smith.index(4096),
        .client_drop_at = smith.index(16),
        .server_drop_at = smith.index(16),
        .client_reorder_at = smith.index(8),
        .server_reorder_at = smith.index(8),
        .enable_path_mtu = smith.value(bool),
    };
    test_duplex(options) catch |err| {
        std.debug.print("Duplex fixture: {any}\n", .{options});
        return err;
    };
}

fn test_duplex(options: DuplexOptions) !void {
    var pair = try TestPair.init();
    defer pair.deinit();
    pair.client.path_mtu = .init(.{ .enabled = options.enable_path_mtu, .now_us = pair.now_us });
    pair.server.path_mtu = .init(.{ .enabled = options.enable_path_mtu, .now_us = pair.now_us });
    var client_source: [8192]u8 = undefined;
    var server_source: [8192]u8 = undefined;
    for (&client_source, 0..) |*byte, index| byte.* = @truncate(index * 17 + index / 31);
    for (&server_source, 0..) |*byte, index| byte.* = @truncate(index * 29 + index / 47);
    try duplex_write(&pair.client, client_source[0..options.client_length], options, pair.now_us);
    try duplex_write(&pair.server, server_source[0..options.server_length], options, pair.now_us);
    try pair.client.finish(pair.now_us);
    try pair.server.finish(pair.now_us);
    var client_wire: DuplexDirection = .{
        .drop_at = options.client_drop_at,
        .reorder_at = options.client_reorder_at,
    };
    var server_wire: DuplexDirection = .{
        .drop_at = options.server_drop_at,
        .reorder_at = options.server_reorder_at,
    };
    var client_output: [8192]u8 = undefined;
    var server_output: [8192]u8 = undefined;
    var client_read: usize = 0;
    var server_read: usize = 0;
    for (0..16384) |_| {
        pair.now_us += 5000;
        try duplex_transfer(&pair.client, &pair.server, &client_wire, options, pair.now_us);
        try duplex_transfer(&pair.server, &pair.client, &server_wire, options, pair.now_us);
        const client_count = @min(options.quantum, options.server_length - client_read);
        const server_count = @min(options.quantum, options.client_length - server_read);
        client_read += try pair.client.read(client_output[client_read..][0..client_count]);
        server_read += try pair.server.read(server_output[server_read..][0..server_count]);
        try expect_packet_caches(&pair.client);
        try expect_packet_caches(&pair.server);
        if (pair.client.outbound_finished()) try std.testing.expectEqual(
            options.client_length,
            server_read + pair.server.read_length + pair.server.reorder_bytes,
        );
        if (pair.server.outbound_finished()) try std.testing.expectEqual(
            options.server_length,
            client_read + pair.client.read_length + pair.client.reorder_bytes,
        );
        if (client_read != options.server_length or server_read != options.client_length or
            pair.client.state != .closed or pair.server.state != .closed) continue;
        try std.testing.expectEqualSlices(
            u8,
            server_source[0..client_read],
            client_output[0..client_read],
        );
        try std.testing.expectEqualSlices(
            u8,
            client_source[0..server_read],
            server_output[0..server_read],
        );
        try std.testing.expect(pair.client.eof() and pair.server.eof());
        return;
    }
    return error.DuplexProgressStalled;
}

fn duplex_write(connection: *Connection, bytes: []const u8, options: DuplexOptions, now_us: u64) !void {
    const split = @min(options.quantum, bytes.len);
    try std.testing.expectEqual(split, try connection.write(bytes[0..split], now_us));
    try std.testing.expectEqual(bytes.len - split, try connection.write(bytes[split..], now_us));
}

fn duplex_transfer(
    from: *Connection,
    to: *Connection,
    direction: *DuplexDirection,
    options: DuplexOptions,
    now_us: u64,
) !void {
    var held: [1500]u8 = undefined;
    var held_length: usize = 0;
    for (0..options.batch_max) |_| {
        const bytes = (try from.poll(now_us)) orelse break;
        try expect_packet_caches(from);
        try from.sent(now_us);
        try expect_packet_caches(from);
        const ordinal = direction.ordinal;
        direction.ordinal += 1;
        if (ordinal == direction.drop_at) continue;
        if (ordinal == direction.reorder_at) {
            @memcpy(held[0..bytes.len], bytes);
            held_length = bytes.len;
            continue;
        }
        try to.ingest(bytes, now_us);
        try expect_packet_caches(to);
    }
    if (held_length != 0) try to.ingest(held[0..held_length], now_us);
    try expect_packet_caches(to);
}

test "uTP connection: selective ACK recovery counts only received packets after each hole" {
    for ([_]usize{ 3, 6 }) |second_hole| try test_sack_holes(second_hole);
}

fn test_sack_holes(second_hole: usize) !void {
    var pair = try TestPair.init();
    defer pair.deinit();
    pair.client.congestion.window_bytes = 8 * payload_bytes_default;
    const source: [8 * payload_bytes_default]u8 = @splat(53);
    try std.testing.expectEqual(source.len, try pair.client.write(&source, pair.now_us));
    var held: [2][1500]u8 = undefined;
    var held_lengths: [2]usize = undefined;
    var final_ack: [1500]u8 = undefined;
    var ack_length: usize = 0;
    for (0..8) |index| {
        pair.now_us += 2000;
        const bytes = (try pair.client.poll(pair.now_us)).?;
        try pair.client.sent(pair.now_us);
        if (index == 0 or index == second_hole) {
            const slot: usize = if (index == 0) 0 else 1;
            @memcpy(held[slot][0..bytes.len], bytes);
            held_lengths[slot] = bytes.len;
            continue;
        }
        try pair.server.ingest(bytes, pair.now_us);
        const ack = (try pair.server.poll(pair.now_us)).?;
        @memcpy(final_ack[0..ack.len], ack);
        ack_length = ack.len;
        try pair.server.sent(pair.now_us);
    }
    try pair.client.ingest(final_ack[0..ack_length], pair.now_us);
    try std.testing.expect(pair.client.outgoing(0).resend);
    try std.testing.expectEqual(second_hole == 3, pair.client.outgoing(second_hole).resend);
    for (0..8) |index| {
        if (index == 0 or index == second_hole) continue;
        const entry = pair.client.outgoing(index);
        try std.testing.expect(entry.acknowledged and !entry.resend);
    }
    for (0..2) |index| {
        pair.now_us += 1000;
        try pair.server.ingest(held[index][0..held_lengths[index]], pair.now_us);
        try std.testing.expect(try pair.move(&pair.server, &pair.client));
    }
    var output: [source.len]u8 = undefined;
    try std.testing.expectEqual(source.len, try pair.server.read(&output));
    try std.testing.expectEqualSlices(u8, &source, &output);
    try std.testing.expectEqual(@as(u8, 0), pair.client.send_count);
}

test "uTP connection: SACK hole fast recovery duplicates and rollover retain exact stream" {
    var pair = try TestPair.init();
    defer pair.deinit();
    pair.client.congestion.window_bytes = 8 * payload_bytes_default;
    var source: [4 * payload_bytes_default]u8 = undefined;
    for (&source, 0..) |*byte, index| byte.* = @truncate(index * 17);
    try std.testing.expectEqual(source.len, try pair.client.write(&source, pair.now_us));
    var final_ack: [1500]u8 = undefined;
    var ack_length: usize = 0;
    for (0..4) |index| {
        pair.now_us += 1000;
        const bytes = (try pair.client.poll(pair.now_us)).?;
        try pair.client.sent(pair.now_us);
        if (index == 0) continue;
        try pair.server.ingest(bytes, pair.now_us);
        const ack = (try pair.server.poll(pair.now_us)).?;
        @memcpy(final_ack[0..ack.len], ack);
        ack_length = ack.len;
        try pair.server.sent(pair.now_us);
        try pair.client.ingest(ack, pair.now_us);
    }
    try std.testing.expectEqual(@as(u32, 0), pair.server.read_length);
    const retransmission = (try pair.client.poll(pair.now_us)).?;
    try std.testing.expectEqual(@as(u16, 65535), (try packet.decode(retransmission)).seq_nr);
    var saved: [1500]u8 = undefined;
    @memcpy(saved[0..retransmission.len], retransmission);
    try pair.client.sent(pair.now_us);
    for (0..16) |_| {
        pair.now_us += 1000;
        try pair.client.ingest(final_ack[0..ack_length], pair.now_us);
        try std.testing.expectEqual(@as(?[]const u8, null), try pair.client.poll(pair.now_us));
    }
    try pair.server.ingest(saved[0..retransmission.len], pair.now_us);
    try std.testing.expect(try pair.move(&pair.server, &pair.client));
    var output: [source.len]u8 = undefined;
    try std.testing.expectEqual(source.len, try pair.server.read(&output));
    try std.testing.expectEqualSlices(u8, &source, &output);
    try std.testing.expectEqual(@as(u8, 0), pair.client.send_count);
    try std.testing.expectEqual(@as(u32, 1), pair.client.congestion.losses);
}

test "uTP connection: invalid cumulative ACK cannot authenticate SACK or discard valid data" {
    var pair = try TestPair.init();
    defer pair.deinit();
    const input: [4 * payload_bytes_default]u8 = @splat(0x31);
    _ = try pair.client.write(&input, pair.now_us);
    _ = (try pair.client.poll(pair.now_us)).?;
    try pair.client.sent(pair.now_us);
    var bytes: [1500]u8 = undefined;
    const sack: [252]u8 = @splat(255);
    var response: packet.Packet = .{
        .kind = .data,
        .connection_id = pair.client.receive_id,
        .timestamp_us = @truncate(pair.now_us),
        .timestamp_difference_us = 0,
        .window_size = receive_bytes_max,
        .seq_nr = pair.server.send_next,
        .ack_nr = pair.client.send_next,
        .payload = "z",
        .sack = &sack,
    };
    try pair.client.ingest(try packet.encode(response, &bytes), pair.now_us);
    try std.testing.expectEqual(@as(u8, 4), pair.client.send_count);
    for (0..4) |index| try std.testing.expect(!pair.client.outgoing(index).acknowledged);
    var output: [1]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 1), try pair.client.read(&output));
    try std.testing.expectEqual(@as(u8, 'z'), output[0]);
    response.kind = .state;
    response.payload = &.{};
    response.ack_nr = pair.client.send_base -% 1000;
    try pair.client.ingest(try packet.encode(response, &bytes), pair.now_us);
    for (0..4) |index| try std.testing.expect(!pair.client.outgoing(index).acknowledged);
    response.ack_nr = pair.client.send_base +% 2;
    try pair.client.ingest(try packet.encode(response, &bytes), pair.now_us);
    for (0..4) |index| try std.testing.expect(!pair.client.outgoing(index).acknowledged);
}

test "uTP connection: zero and subpacket windows recover a lost window update and FIN" {
    try test_window_recovery(receive_bytes_max);
    try test_window_recovery(receive_bytes_max - 1);
}

test "uTP connection: consuming acknowledged data with spare capacity coalesces window updates" {
    var pair = try TestPair.init();
    defer pair.deinit();
    const source: [payload_bytes_default]u8 = @splat(42);
    try std.testing.expectEqual(source.len, try pair.client.write(&source, pair.now_us));
    try pair.cycle();
    try std.testing.expectEqual(@as(u8, 0), pair.client.send_count);
    var output: [payload_bytes_default]u8 = undefined;
    for (&output) |*byte| {
        try std.testing.expectEqual(@as(usize, 1), try pair.server.read(@as(*[1]u8, byte)));
        try std.testing.expectEqual(@as(?[]const u8, null), try pair.server.poll(pair.now_us));
    }
    try std.testing.expectEqualSlices(u8, &source, &output);
    try pair.client.finish(pair.now_us);
    try pair.server.finish(pair.now_us);
    try pair.cycle();
    try std.testing.expect(pair.client.outbound_finished() and pair.server.outbound_finished());
}

test "uTP connection: coalesced window updates preserve bounded reader progress fuzz" {
    try std.testing.fuzz({}, fuzz_reader_progress, .{});
}

test "uTP connection: reopening advertises capacity for the largest accepted peer payload" {
    var pair = try TestPair.init();
    defer pair.deinit();
    const source: [receive_bytes_max]u8 = @splat(42);
    try pair.fill(&source);
    try std.testing.expectEqual(@as(u32, 0), pair.client.remote_window);
    var output: [packet.packet_bytes_max - packet.header_bytes]u8 = undefined;
    try std.testing.expectEqual(
        payload_bytes_default,
        try pair.server.read(output[0..payload_bytes_default]),
    );
    try std.testing.expect(try pair.move(&pair.server, &pair.client));
    try std.testing.expectEqual(@as(u32, payload_bytes_default), pair.client.remote_window);
    try std.testing.expectEqual(
        output.len - payload_bytes_default,
        try pair.server.read(output[payload_bytes_default..]),
    );
    try std.testing.expect(try pair.move(&pair.server, &pair.client));
    try std.testing.expectEqual(@as(u32, output.len), pair.client.remote_window);
    try std.testing.expectEqualSlices(u8, source[0..output.len], &output);
    const foreign: [output.len]u8 = @splat(47);
    var datagram: [packet.packet_bytes_max]u8 = undefined;
    pair.now_us += 1000;
    try pair.server.ingest(try packet.encode(.{
        .kind = .data,
        .connection_id = pair.server.receive_id,
        .seq_nr = pair.client.send_next,
        .ack_nr = pair.client.receive_ack,
        .window_size = receive_bytes_max,
        .timestamp_us = @truncate(pair.now_us),
        .timestamp_difference_us = 1000,
        .payload = &foreign,
    }, &datagram), pair.now_us);
    try std.testing.expectEqual(@as(u32, 0), pair.server.window());
    var consumed: usize = 0;
    while (consumed < receive_bytes_max) {
        const count = try pair.server.read(&output);
        try std.testing.expect(count > 0);
        for (output[0..count], 0..) |byte, index| {
            const expected: u8 = if (consumed + index < source.len - foreign.len) 42 else 47;
            try std.testing.expectEqual(expected, byte);
        }
        consumed += count;
    }
    try std.testing.expectEqual(@as(u32, receive_bytes_max), pair.server.window());
}

test "uTP connection: discarding unread data reopens the full window without keeping a byte" {
    var pair = try TestPair.init();
    defer pair.deinit();
    const source: [receive_bytes_max]u8 = @splat(42);
    try pair.fill(&source);
    try std.testing.expectEqual(@as(u32, 0), pair.client.remote_window);
    pair.server.discard_received();
    try std.testing.expect(pair.server.ack_due);
    try std.testing.expect(try pair.move(&pair.server, &pair.client));
    try std.testing.expectEqual(@as(u32, receive_bytes_max), pair.client.remote_window);
    var output: [4]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 0), try pair.server.read(&output));
    _ = try pair.client.write("next", pair.now_us);
    try std.testing.expect(try pair.move(&pair.client, &pair.server));
    try std.testing.expectEqual(output.len, try pair.server.read(&output));
    try std.testing.expectEqualStrings("next", &output);
}

fn fuzz_reader_progress(_: void, smith: *std.testing.Smith) !void {
    var pair = try TestPair.init();
    defer pair.deinit();
    pair.narrow(fuzz_window_bytes);
    const source = try std.testing.allocator.alloc(u8, 2 * fuzz_window_bytes);
    defer std.testing.allocator.free(source);
    const output = try std.testing.allocator.alloc(u8, source.len);
    defer std.testing.allocator.free(output);
    for (source, 0..) |*byte, index| byte.* = @truncate(index * 31 + index / 29);
    const quantum = 256 + smith.index(4096 - 256 + 1);
    const period = 1 + smith.index(4);
    var written: usize = 0;
    var received: usize = 0;
    const reads = (source.len + quantum - 1) / quantum;
    for (0..reads * period + 4096) |iteration| {
        written += try pair.client.write(source[written..], pair.now_us);
        try pair.cycle();
        if (iteration % period == 0) {
            const limit = @min(output.len, received + quantum);
            received += try pair.server.read(output[received..limit]);
        }
        try std.testing.expect(pair.server.window() <= receive_bytes_max);
        if (received == source.len and pair.client.send_count == 0) break;
    }
    try std.testing.expectEqual(source.len, written);
    try std.testing.expectEqual(source.len, received);
    try std.testing.expectEqualSlices(u8, source, output);
    try pair.client.finish(pair.now_us);
    try pair.server.finish(pair.now_us);
    try pair.cycle();
    try std.testing.expect(pair.client.outbound_finished() and pair.server.outbound_finished());
}

fn test_window_recovery(length_bytes: usize) !void {
    var pair = try TestPair.init();
    defer pair.deinit();
    const input: [receive_bytes_max]u8 = @splat(0x41);
    const source = input[0..length_bytes];
    try pair.fill(source);
    try std.testing.expectEqual(@as(u32, @intCast(length_bytes)), pair.server.read_length);
    try std.testing.expectEqual(receive_bytes_max - length_bytes, pair.client.remote_window);
    _ = try pair.client.write("tail", pair.now_us);
    try pair.client.finish(pair.now_us);
    try std.testing.expectEqual(@as(?[]const u8, null), try pair.client.poll(pair.now_us));
    pair.now_us += zero_window_probe_us;
    try std.testing.expect(try pair.move(&pair.client, &pair.server));
    try std.testing.expect(try pair.move(&pair.server, &pair.client));
    var output: [receive_bytes_max + 4]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 4096), try pair.server.read(output[0..4096]));
    const lost_update = (try pair.server.poll(pair.now_us)).?;
    try std.testing.expect((try packet.decode(lost_update)).window_size > 0);
    try pair.server.sent(pair.now_us);
    pair.now_us += zero_window_probe_us;
    try pair.cycle();
    const count = try pair.server.read(output[4096..]);
    try std.testing.expectEqual(length_bytes + 4 - 4096, count);
    try std.testing.expectEqualSlices(u8, source, output[0..length_bytes]);
    try std.testing.expectEqualSlices(u8, "tail", output[length_bytes..][0..4]);
    try pair.cycle();
    try std.testing.expect(pair.client.outbound_finished());
    try std.testing.expect(pair.server.eof());
}

test "uTP connection: SYN loss duplicate acceptance retransmission and exhaustion are bounded" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var client = try Connection.start_client(workspace, .{
        .connection_id = 9,
        .seq_nr = 47,
        .now_us = 0,
    });
    var now_us: u64 = 0;
    for (0..transmissions_max) |_| {
        const bytes = (try client.poll(now_us)).?;
        const syn = try packet.decode(bytes);
        try std.testing.expectEqual(packet.Kind.syn, syn.kind);
        try std.testing.expectEqual(@as(u16, 47), syn.seq_nr);
        try std.testing.expectEqual(@as(u16, 9), syn.connection_id);
        try client.sent(now_us);
        now_us += client.congestion.rto_us;
    }
    try std.testing.expectError(error.Timeout, client.poll(now_us));
    try std.testing.expectEqual(State.failed, client.state);
}

test "uTP connection: tuning bounds SYN resends and the initial connect timeout" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const tuning: Tuning = .{ .syn_resends = 1, .connect_timeout_us = 3000000 };
    var client = try Connection.start_client(workspace, .{
        .connection_id = 9,
        .seq_nr = 47,
        .now_us = 0,
        .tuning = tuning,
    });
    try std.testing.expectEqual(@as(u64, 3000000), client.congestion.rto_us);
    var now_us: u64 = 0;
    for (0..2) |_| {
        _ = (try client.poll(now_us)).?;
        try client.sent(now_us);
        now_us += client.congestion.rto_us;
    }
    try std.testing.expectError(error.Timeout, client.poll(now_us));
    try std.testing.expectError(error.InvalidUtpSettings, Connection.start_client(workspace, .{
        .seq_nr = 1,
        .now_us = 0,
        .tuning = .{ .num_resends = 0 },
    }));
    var source: TuningSource = .{};
    try source.publish(std.testing.io, .{ .congestion = .{ .loss_multiplier_pct = 80 } });
    try std.testing.expectEqual(@as(u32, 1), source.generation.load(.acquire));
    const published = source.read(std.testing.io);
    try std.testing.expectEqual(@as(u8, 80), published.congestion.loss_multiplier_pct);
    try std.testing.expectError(
        error.InvalidUtpSettings,
        source.publish(std.testing.io, .{ .congestion = .{ .gain_factor = 0 } }),
    );
}

const Faults = struct {
    held: [1500]u8 = undefined,
    held_length: usize = 0,
    seed: u64 = 0x9e3779b97f4a7c15,
    drops: u32 = 0,
    drop_limit: u32 = std.math.maxInt(u32),
    duplicates: u32 = 0,
    reorders: u32 = 0,

    fn transfer(self: *Faults, pair: *TestPair) !void {
        pair.now_us += 1000;
        const bytes = (try pair.client.poll(pair.now_us)) orelse return;
        try pair.client.sent(pair.now_us);
        self.seed ^= self.seed << 13;
        self.seed ^= self.seed >> 7;
        self.seed ^= self.seed << 17;
        if (self.seed % 7 == 0 and self.drops < self.drop_limit) {
            self.drops += 1;
            return;
        }
        if (self.held_length == 0 and self.seed % 5 == 0) {
            @memcpy(self.held[0..bytes.len], bytes);
            self.held_length = bytes.len;
            return;
        }
        pair.now_us += 1;
        try pair.server.ingest(bytes, pair.now_us);
        if (self.seed % 3 == 0) {
            try pair.server.ingest(bytes, pair.now_us);
            self.duplicates += 1;
        }
        if (self.held_length != 0) {
            try pair.server.ingest(self.held[0..self.held_length], pair.now_us);
            self.held_length = 0;
            self.reorders += 1;
        }
    }
};

test "uTP connection: deterministic lossy reordered stream survives repeated queue reuse" {
    var pair = try TestPair.init();
    defer pair.deinit();
    const source = try std.testing.allocator.alloc(u8, 300000);
    defer std.testing.allocator.free(source);
    const output = try std.testing.allocator.alloc(u8, source.len);
    defer std.testing.allocator.free(output);
    for (source, 0..) |*byte, index| byte.* = @truncate(index * 31 + index / 29);
    var written: usize = 0;
    var received: usize = 0;
    var faults: Faults = .{};
    for (0..10000) |iteration| {
        written += try pair.client.write(source[written..], pair.now_us);
        for (0..8) |_| {
            try faults.transfer(&pair);
            _ = try pair.move(&pair.server, &pair.client);
        }
        if (iteration % 3 == 0) received += try pair.server.read(output[received..]);
        if (received == source.len and pair.client.send_count == 0) break;
        pair.now_us += 10000;
    }
    try std.testing.expectEqual(source.len, written);
    try std.testing.expectEqual(source.len, received);
    try std.testing.expectEqualSlices(u8, source, output);
    try std.testing.expect(faults.drops > 0 and faults.duplicates > 0 and faults.reorders > 0);
    try pair.client.finish(pair.now_us);
    try pair.server.finish(pair.now_us);
    try pair.cycle();
    try std.testing.expect(pair.client.outbound_finished() and pair.server.outbound_finished());
}

test "uTP connection: bounded hostile datagrams and acknowledgements fuzz" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    try std.testing.fuzz(workspace, fuzz_connection, .{});
}

test "uTP connection: batched ACK loss reorder and window recovery fuzz" {
    try std.testing.fuzz({}, fuzz_ack_batches, .{});
}

test "uTP connection: batched ACK faults retain progress through a paced subpacket window" {
    try test_ack_batches(.{
        .batch_max = 5,
        .ack_drop_at = 1,
        .quantum = 717,
        .period = 4,
        .seed = 11258546413036584549,
    });
}

test "uTP connection: flow controlled fast resend still expires later outstanding packets" {
    var pair = try TestPair.init();
    defer pair.deinit();
    const source: [2 * payload_bytes_default]u8 = @splat(0x41);
    _ = try pair.client.write(&source, pair.now_us);
    for (0..2) |_| {
        _ = (try pair.client.poll(pair.now_us)).?;
        try pair.client.sent(pair.now_us);
    }
    var encoded: [packet.packet_bytes_max]u8 = undefined;
    const ack = try packet.encode(.{
        .kind = .state,
        .connection_id = pair.client.receive_id,
        .timestamp_us = @truncate(pair.now_us),
        .timestamp_difference_us = 0,
        .window_size = receive_bytes_max,
        .seq_nr = pair.server.send_next,
        .ack_nr = pair.server.receive_ack,
    }, &encoded);
    for (0..3) |_| try pair.client.ingest(ack, pair.now_us);
    try std.testing.expect(pair.client.outgoing(0).resend);
    try std.testing.expect(!pair.client.outgoing(1).resend);
    pair.client.remote_window = 0;
    try std.testing.expectEqual(@as(?[]const u8, null), try pair.client.poll(pair.now_us));
    pair.now_us += pair.client.congestion.rto_us + 1;
    pair.client.remote_window = receive_bytes_max;
    const retransmit = (try pair.client.poll(pair.now_us)) orelse return error.TestResendStalled;
    try std.testing.expectEqual(pair.client.send_base, (try packet.decode(retransmit)).seq_nr);
    try pair.client.sent(pair.now_us);
    try pair.server.ingest(retransmit, pair.now_us);
    try pair.cycle();
    var output: [source.len]u8 = undefined;
    try std.testing.expectEqual(output.len, try pair.server.read(&output));
    try std.testing.expectEqualSlices(u8, &source, &output);
    try std.testing.expectEqual(@as(u8, 0), pair.client.send_count);
}

test "uTP connection: blocked recovery fuzz seed delivers exact bytes and closes both directions" {
    try test_ack_batches(.{
        .batch_max = 7,
        .ack_drop_at = 4,
        .quantum = 2205,
        .period = 3,
        .seed = 13440843904483837283,
    });
}

test "uTP connection: batched ACK scheduling stress seed retains stream progress" {
    try test_ack_batches(.{
        .batch_max = 4,
        .ack_drop_at = 1,
        .quantum = 1887,
        .period = 4,
        .seed = 2794076492586237639,
    });
}

test "uTP connection: slow reader scheduling precedes a distant network timeout" {
    try test_ack_batches(.{
        .batch_max = 6,
        .ack_drop_at = 6,
        .quantum = 342,
        .period = 4,
        .seed = 2746101299061729735,
    });
}

fn fuzz_ack_batches(_: void, smith: *std.testing.Smith) !void {
    const options: AckBatchFixture = .{
        .batch_max = 1 + smith.index(8),
        .ack_drop_at = smith.index(8),
        .quantum = 256 + smith.index(4096 - 256 + 1),
        .period = 1 + smith.index(4),
        .seed = smith.value(u64) | 1,
        .ack_delay_us = @as(u32, @intCast(smith.index(5))) * 500,
    };
    test_ack_batches(options) catch |err| {
        std.debug.print("ACK batch fixture: {any}\n", .{options});
        return err;
    };
}

const AckBatchFixture = struct {
    batch_max: usize,
    ack_drop_at: usize,
    quantum: usize,
    period: usize,
    seed: u64,
    window_bytes: u32 = fuzz_window_bytes,
    ack_delay_us: u32 = 0,
};

fn test_ack_batches(options: AckBatchFixture) !void {
    var pair = try TestPair.init();
    defer pair.deinit();
    pair.narrow(options.window_bytes);
    pair.server.ack_delay_us = options.ack_delay_us;
    const source = try std.testing.allocator.alloc(u8, 2 * options.window_bytes);
    defer std.testing.allocator.free(source);
    const output = try std.testing.allocator.alloc(u8, source.len);
    defer std.testing.allocator.free(output);
    for (source, 0..) |*byte, index| byte.* = @truncate(index * 17 + index / 31);
    var faults: Faults = .{ .seed = options.seed, .drop_limit = 2 };
    var written: usize = 0;
    var received: usize = 0;
    const read_iterations = ((source.len + options.quantum - 1) / options.quantum) * options.period;
    const iterations_max = read_iterations + 4096;
    for (0..iterations_max) |iteration| {
        const sent_before = pair.client.payload_bytes_sent;
        const received_before = received;
        written += try pair.client.write(source[written..], pair.now_us);
        for (0..options.batch_max) |_| try faults.transfer(&pair);
        if (iteration == options.ack_drop_at) {
            pair.now_us += 1000;
            if (try pair.server.poll(pair.now_us)) |_| try pair.server.sent(pair.now_us);
        } else _ = try pair.move(&pair.server, &pair.client);
        if (iteration % options.period == 0) {
            const limit = @min(output.len, received + options.quantum);
            received += try pair.server.read(output[received..limit]);
        }
        try std.testing.expect(pair.server.window() <= receive_bytes_max);
        if (received == source.len and pair.client.send_count == 0) break;
        try advance_ack_batch(&pair, received != received_before or
            pair.client.payload_bytes_sent != sent_before);
    }
    if (written != source.len) {
        const head = pair.client.outgoing(0);
        std.debug.print("stalled {d}/{d}, time {d}, cwnd {d}, flight {d}, rtt {d}, rto {d}, " ++
            "head transmissions {d}, head resend {}, head age {d}, receiver ack {}\n", .{
            written,                 received,                               pair.now_us,                   pair.client.congestion.window_bytes,
            pair.client.in_flight(), pair.client.congestion.smoothed_rtt_us, pair.client.congestion.rto_us, head.transmissions,
            head.resend,             pair.now_us - head.sent_at_us,          pair.server.ack_due,
        });
    }
    try std.testing.expectEqual(source.len, written);
    try std.testing.expectEqual(source.len, received);
    try std.testing.expectEqualSlices(u8, source, output);
    try pair.client.finish(pair.now_us);
    try pair.server.finish(pair.now_us);
    try pair.cycle();
    try std.testing.expect(pair.client.outbound_finished() and pair.server.outbound_finished());
}

fn advance_ack_batch(pair: *TestPair, progressed: bool) !void {
    var wait_us: u64 = 10000;
    if (!progressed and !pair.server.ack_due and pair.server.read_length == 0) {
        const client = &pair.client;
        const wake_us = try client.wait_deadline(pair.now_us, std.math.maxInt(u64));
        if (wake_us != std.math.maxInt(u64) and wake_us > pair.now_us)
            wait_us = @max(wait_us, wake_us - pair.now_us);
    }
    pair.now_us += wait_us;
}

fn fuzz_connection(workspace: *Workspace, smith: *std.testing.Smith) !void {
    var bytes: [1500]u8 = undefined;
    const initial: packet.Packet = .{
        .kind = .syn,
        .connection_id = 123,
        .timestamp_us = 0,
        .timestamp_difference_us = 0,
        .window_size = receive_bytes_max,
        .seq_nr = 65530,
        .ack_nr = 0,
    };
    var connection = try Connection.accept(workspace, try packet.encode(initial, &bytes), .{
        .seq_nr = 65530,
        .now_us = 0,
        .enable_path_mtu = smith.value(bool),
    });
    connection.defer_fin_ack = smith.value(bool);
    connection.ack_delay_us = if (smith.value(bool)) 500 else 0;
    const data: [4 * payload_bytes_default]u8 = @splat(0x55);
    _ = try connection.write(&data, 0);
    var payload: [128]u8 = undefined;
    var sack: [8]u8 = undefined;
    for (0..24) |index| {
        const now_us = index * 100000;
        if (connection.poll(now_us) catch null) |outgoing| {
            const message = try packet.decode(outgoing);
            if (connection.defer_fin_ack and connection.remote_fin and
                !connection.fin_acknowledged and message.kind != .fin)
                try std.testing.expectEqual(connection.receive_ack -% 1, message.ack_nr);
            try connection.sent(now_us);
        }
        const raw = if (smith.value(bool)) bytes[0..smith.slice(&bytes)] else blk: {
            var message = initial;
            message.kind = @fromBackingInt(@intCast(smith.index(5)));
            message.connection_id = if (smith.value(bool)) 124 else smith.value(u16);
            message.seq_nr = 65530 +% @as(u16, @intCast(smith.index(80)));
            message.ack_nr = 65520 +% @as(u16, @intCast(smith.index(80)));
            message.window_size = smith.value(u32);
            message.timestamp_us = smith.value(u32);
            message.timestamp_difference_us = smith.value(u32);
            message.payload = if (message.kind == .data or message.kind == .fin)
                payload[0..smith.slice(&payload)]
            else
                &.{};
            message.sack = if (smith.value(bool)) sack[0..smith.slice(&sack)] else &.{};
            break :blk packet.encode(message, &bytes) catch continue;
        };
        connection.ingest(raw, now_us) catch {};
        if (smith.value(bool)) {
            _ = connection.read(&payload) catch 0;
            if (connection.defer_fin_ack and connection.eof()) connection.finish(now_us) catch {};
        }
        const wake_us: ?u64 = connection.wait_deadline(now_us, now_us + 25000) catch null;
        if (wake_us) |wake| try std.testing.expect(wake >= now_us and wake <= now_us + 25000);
        try std.testing.expect(connection.send_count <= send_slots_max);
        const buffered = connection.read_length + connection.reorder_bytes;
        try std.testing.expect(buffered <= receive_bytes_max);
        try std.testing.expect(connection.congestion.window_bytes <= congestion.window_bytes_max);
        try std.testing.expect(connection.congestion.window_bytes >= congestion.window_bytes_min);
        try std.testing.expect(connection.congestion.rto_us <= congestion.rto_us_max);
        try std.testing.expect(connection.pacing_credit_q32 <= connection.pacing_credit_limit());
        try expect_packet_caches(&connection);
    }
}

test "uTP connection: terminal STATE retains FIN sequence across rollover and duplicate FIN" {
    var pair = try TestPair.init();
    defer pair.deinit();
    const now = pair.now_us;
    pair.server.defer_fin_ack = true;
    try pair.client.finish(now);
    const local_fin = (try pair.client.poll(now)).?;
    const local_sequence = (try packet.decode(local_fin)).seq_nr;
    try std.testing.expectEqual(@as(u16, 65535), local_sequence);
    try pair.client.sent(now);
    try std.testing.expectEqual(@as(u16, 0), pair.client.send_next);
    try pair.server.ingest(local_fin, now + 1);
    try pair.server.finish(now + 1);
    const remote_fin = (try pair.server.poll(now + 1)).?;
    const remote_sequence = (try packet.decode(remote_fin)).seq_nr;
    try pair.server.sent(now + 1);
    try pair.client.ingest(remote_fin, now + 2);
    try std.testing.expectEqual(State.closed, pair.client.state);
    const first = try packet.decode((try pair.client.poll(now + 2)).?);
    try std.testing.expectEqual(packet.Kind.state, first.kind);
    try std.testing.expectEqual(local_sequence, first.seq_nr);
    try std.testing.expectEqual(remote_sequence, first.ack_nr);
    try pair.client.sent(now + 2);
    try pair.client.ingest(remote_fin, now + 3);
    const repeated = try packet.decode((try pair.client.poll(now + 3)).?);
    try std.testing.expectEqual(local_sequence, repeated.seq_nr);
    try std.testing.expectEqual(remote_sequence, repeated.ack_nr);
}

test "uTP connection: local FIN acknowledgement preserves half close and final ACK after closed" {
    var pair = try TestPair.init();
    defer pair.deinit();
    try pair.client.finish(pair.now_us);
    try std.testing.expect(try pair.move(&pair.client, &pair.server));
    try std.testing.expect(try pair.move(&pair.server, &pair.client));
    try std.testing.expect(pair.client.outbound_finished());
    try std.testing.expect(!pair.client.eof());
    try std.testing.expectEqual(State.closing, pair.client.state);
    try std.testing.expect(pair.server.eof());
    try pair.server.finish(pair.now_us);
    const fin = (try pair.server.poll(pair.now_us)).?;
    var copy: [1500]u8 = undefined;
    @memcpy(copy[0..fin.len], fin);
    try pair.server.sent(pair.now_us);
    try pair.client.ingest(fin, pair.now_us);
    try std.testing.expectEqual(State.closed, pair.client.state);
    try std.testing.expect(try pair.move(&pair.client, &pair.server));
    try std.testing.expectEqual(State.closed, pair.server.state);
    try pair.client.ingest(copy[0..fin.len], pair.now_us);
    const repeated_ack = (try pair.client.poll(pair.now_us)).?;
    try std.testing.expectEqual(packet.Kind.state, (try packet.decode(repeated_ack)).kind);
    try pair.client.sent(pair.now_us);
}

test "uTP connection: lost SYNACK ignores early passive DATA and preserves stream sequence" {
    var pair = try TestPair.init();
    defer pair.deinit();
    pair.client = try Connection.start_client(pair.client.workspace, .{
        .connection_id = 17,
        .seq_nr = 99,
        .now_us = 0,
    });
    const syn = (try pair.client.poll(0)).?;
    try pair.client.sent(0);
    pair.server = try Connection.accept(pair.server.workspace, syn, .{
        .seq_nr = 65000,
        .now_us = 1000,
    });
    _ = (try pair.server.poll(1000)).?;
    try pair.server.sent(1000);
    _ = try pair.server.write("first", 1000);
    const early = (try pair.server.poll(1000)).?;
    try pair.server.sent(1000);
    try pair.client.ingest(early, 2000);
    try std.testing.expectEqual(State.syn_sent, pair.client.state);
    pair.now_us = 1100000;
    try std.testing.expect(try pair.move(&pair.client, &pair.server));
    const synack = (try pair.server.poll(pair.now_us)).?;
    try std.testing.expectEqual(packet.Kind.state, (try packet.decode(synack)).kind);
    try std.testing.expectEqual(@as(u16, 65000), (try packet.decode(synack)).seq_nr);
    try pair.server.sent(pair.now_us);
    try pair.client.ingest(synack, pair.now_us);
    try std.testing.expectEqual(State.connected, pair.client.state);
    try std.testing.expectEqual(@as(u16, 64999), pair.client.receive_ack);
    try pair.cycle();
    var output: [5]u8 = undefined;
    try std.testing.expectEqual(output.len, try pair.client.read(&output));
    try std.testing.expectEqualSlices(u8, "first", &output);
}

fn fixed_pacing_rate(connection: *Connection, current_us: u64, window_bytes: u32) void {
    connection.settle_pacing(current_us);
    connection.congestion.window_bytes = window_bytes;
    connection.congestion.smoothed_rtt_us = 100000;
}

test "uTP connection: pacing wake precedes adapter polling without rounding down credit" {
    var pair = try TestPair.init();
    defer pair.deinit();
    const now = pair.now_us;
    fixed_pacing_rate(&pair.client, now, 11);
    pair.client.pacing_credit_q32 = 0;
    _ = try pair.client.write("x", now);
    try std.testing.expectEqual(@as(?[]const u8, null), try pair.client.poll(now));
    try std.testing.expectEqual(now + 1000, try pair.client.wait_deadline(now, now + 1000));
    try std.testing.expectEqual(now + 9091, try pair.client.wait_deadline(now, now + 25000));
    try std.testing.expectEqual(now + 9091, try pair.client.wait_deadline(now + 1, now + 25000));
    try std.testing.expectEqual(@as(u64, 0), pair.client.pacing_credit_q32);
    try std.testing.expectEqual(@as(?[]const u8, null), try pair.client.poll(now + 9090));
    const bytes = (try pair.client.poll(now + 9091)).?;
    try std.testing.expectEqualSlices(u8, "x", (try packet.decode(bytes)).payload);
    try std.testing.expectEqual(now + 9091, try pair.client.wait_deadline(now + 9091, now + 25000));
}

test "uTP connection: a collapsed window sends one ACK-clocked packet without pacing stall" {
    var pair = try TestPair.init();
    defer pair.deinit();
    const now = pair.now_us;
    fixed_pacing_rate(&pair.client, now, congestion.window_bytes_min);
    pair.client.congestion.smoothed_rtt_us = 1000000;
    pair.client.pacing_credit_q32 = 0;
    const source: [2 * payload_bytes_default]u8 = @splat(0x5a);
    try std.testing.expectEqual(source.len, try pair.client.write(&source, now));
    try std.testing.expectEqual(now, try pair.client.wait_deadline(now, now + 60000000));
    const first = (try pair.client.poll(now)) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(payload_bytes_default, (try packet.decode(first)).payload.len);
    try pair.client.sent(now);
    try std.testing.expectEqual(@as(?[]const u8, null), try pair.client.poll(now + 1000));
    try pair.server.ingest(first, now + 1000);
    const ack = (try pair.server.poll(now + 1000)) orelse return error.TestUnexpectedResult;
    try pair.server.sent(now + 1000);
    try pair.client.ingest(ack, now + 2000);
    try std.testing.expectEqual(@as(u32, 0), pair.client.in_flight());
    const second = (try pair.client.poll(now + 2000)) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(packet.Kind.data, (try packet.decode(second)).kind);
}

test "uTP connection: receive waits stop at RTO and do not spin behind a full window" {
    var pair = try TestPair.init();
    defer pair.deinit();
    const now = pair.now_us;
    pair.client.congestion.window_bytes = payload_bytes_default;
    const source: [2 * payload_bytes_default]u8 = @splat(0x51);
    _ = try pair.client.write(&source, now);
    const first = (try packet.decode((try pair.client.poll(now)).?)).seq_nr;
    try pair.client.sent(now);
    try std.testing.expectEqual(@as(?[]const u8, null), try pair.client.poll(now));
    try std.testing.expectEqual(now + 25000, try pair.client.wait_deadline(now, now + 25000));
    const retry_us = now + pair.client.congestion.rto_us;
    try std.testing.expectEqual(retry_us, try pair.client.wait_deadline(now, retry_us + 25000));
    try std.testing.expectEqual(@as(?[]const u8, null), try pair.client.poll(retry_us - 1));
    const retry = try packet.decode((try pair.client.poll(retry_us)).?);
    try std.testing.expectEqual(first, retry.seq_nr);
}

test "uTP connection: persist wake preserves both probe spacing and fractional pacing" {
    for ([_]u64{ 100000, 1000000 }) |rtt_us| {
        var pair = try TestPair.init();
        defer pair.deinit();
        const now = pair.now_us;
        fixed_pacing_rate(&pair.client, now, 10);
        pair.client.congestion.smoothed_rtt_us = rtt_us;
        pair.client.pacing_credit_q32 = 0;
        pair.client.remote_window = 0;
        pair.client.last_probe_us = now;
        const source: [payload_bytes_default]u8 = @splat(0x52);
        _ = try pair.client.write(&source, now);
        const probe_us = now + @max(zero_window_probe_us, 120 * rtt_us);
        try std.testing.expectEqual(probe_us, try pair.client.wait_deadline(now, probe_us + 25000));
        try std.testing.expectEqual(@as(?[]const u8, null), try pair.client.poll(probe_us - 1));
        try std.testing.expect((try pair.client.poll(probe_us)) != null);
        try std.testing.expect(pair.client.output_probe);
    }
}

fn paced_delivery(pair: *TestPair, send_at_us: u64) !void {
    const bytes = (try pair.client.poll(send_at_us)) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(packet.Kind.data, (try packet.decode(bytes)).kind);
    try pair.client.sent(send_at_us);
    try pair.server.ingest(bytes, send_at_us + 50000);
    const ack = (try pair.server.poll(send_at_us + 50000)).?;
    try pair.server.sent(send_at_us + 50000);
    try pair.client.ingest(ack, send_at_us + 100000);
    pair.now_us = send_at_us + 100000;
    try std.testing.expectEqual(@as(u32, 0), pair.client.in_flight());
    fixed_pacing_rate(&pair.client, pair.now_us, 10);
}

test "uTP connection: a sub-packet window sends exactly one packet per round trip" {
    var pair = try TestPair.init();
    defer pair.deinit();
    const source: [2 * payload_bytes_default]u8 = @splat(0x41);
    for (0..20) |round| {
        fixed_pacing_rate(&pair.client, pair.now_us, congestion.window_bytes_min);
        pair.client.pacing_credit_q32 = 0;
        if (pair.client.send_count == 0) _ = try pair.client.write(&source, pair.now_us);
        const bytes = (try pair.client.poll(pair.now_us)) orelse return error.TestPacingStall;
        try std.testing.expectEqual(packet.Kind.data, (try packet.decode(bytes)).kind);
        try pair.client.sent(pair.now_us);
        try std.testing.expectEqual(@as(?[]const u8, null), try pair.client.poll(pair.now_us));
        try pair.server.ingest(bytes, pair.now_us + 50000);
        const ack = (try pair.server.poll(pair.now_us + 50000)).?;
        try pair.server.sent(pair.now_us + 50000);
        try pair.client.ingest(ack, pair.now_us + 100000);
        pair.now_us += 100000;
        try std.testing.expectEqual(@as(u32, 0), pair.client.in_flight());
        try std.testing.expectEqual((round + 1) * payload_bytes_default, pair.client.payload_bytes_sent);
        try std.testing.expectEqual(@as(u32, 0), pair.client.congestion.losses);
        try std.testing.expectEqual(@as(u8, 0), pair.client.timeout_rounds);
    }
}

test "uTP connection: pacing growth settles the old rate without retroactive credit" {
    var pair = try TestPair.init();
    defer pair.deinit();
    const initial_us = pair.now_us;
    fixed_pacing_rate(&pair.client, initial_us, 300);
    pair.client.pacing_credit_q32 = 0;
    pair.client.pacing_updated_us = initial_us;
    try std.testing.expect(!pair.client.send_allowed(300, 0, initial_us + 99999));
    try std.testing.expect(pair.client.send_allowed(300, 0, initial_us + 100000));
    pair.client.remote_window = 299;
    try std.testing.expect(!pair.client.send_allowed(300, 0, initial_us + 100000));
    pair.client.remote_window = receive_bytes_max;
    try std.testing.expect(!pair.client.send_allowed(300, 1, initial_us + 100000));
    fixed_pacing_rate(&pair.client, initial_us + 50000, 600);
    try std.testing.expect(!pair.client.send_allowed(300, 0, initial_us + 74999));
    try std.testing.expect(pair.client.send_allowed(300, 0, initial_us + 75000));
    fixed_pacing_rate(&pair.client, initial_us + 50000, payload_bytes_default);
    try std.testing.expect(pair.client.send_allowed(300, 0, initial_us + 50000));
    fixed_pacing_rate(&pair.client, initial_us + 50000, 300);
    try std.testing.expect(!pair.client.send_allowed(300, 0, initial_us + 50000));
    pair.client.pacing_credit_q32 = 0;
    pair.client.pacing_updated_us = std.math.maxInt(u64) - 100;
    try std.testing.expect(!pair.client.send_allowed(300, 0, std.math.maxInt(u64)));
    try std.testing.expect(!pair.client.send_allowed(300, 0, 0));
}

test "uTP connection: pacing charges sends and never throttles STATE acknowledgements" {
    var pair = try TestPair.init();
    defer pair.deinit();
    const source: [payload_bytes_default]u8 = @splat(0x45);
    fixed_pacing_rate(&pair.client, pair.now_us, 10);
    _ = try pair.client.write(&source, pair.now_us);
    const previous_credit = pair.client.pacing_credit_q32;
    const previous_us = pair.client.pacing_updated_us;
    const borrowed = (try pair.client.poll(pair.now_us)).?;
    var copy: [1500]u8 = undefined;
    @memcpy(copy[0..borrowed.len], borrowed);
    const repeated = (try pair.client.poll(pair.now_us + 10000)).?;
    try std.testing.expectEqualSlices(u8, copy[0..borrowed.len], repeated);
    try std.testing.expectEqual(previous_credit, pair.client.pacing_credit_q32);
    try std.testing.expectEqual(previous_us, pair.client.pacing_updated_us);
    const sent_at = pair.now_us + 20000;
    try pair.client.sent(sent_at);
    try std.testing.expectEqual(sent_at, pair.client.pacing_updated_us);
    try std.testing.expectEqual(@as(u64, 0), pair.client.pacing_credit_q32);
    _ = try pair.server.write("x", sent_at);
    const remote = (try pair.server.poll(sent_at)).?;
    try pair.server.sent(sent_at);
    try pair.client.ingest(remote, sent_at);
    const ack = (try pair.client.poll(sent_at)).?;
    try std.testing.expectEqual(packet.Kind.state, (try packet.decode(ack)).kind);
    const before_ack = pair.client.pacing_credit_q32;
    try pair.client.sent(sent_at + 1);
    try std.testing.expectEqual(before_ack, pair.client.pacing_credit_q32);
    try std.testing.expectEqual(sent_at, pair.client.pacing_updated_us);
}

test "uTP connection: absent timestamps yield absent delay instead of a clock offset" {
    var pair = try TestPair.init();
    defer pair.deinit();
    try std.testing.expectEqual(@as(u32, 0), pair.server.reply_delay_us);
    var bytes: [1500]u8 = undefined;
    const message: packet.Packet = .{
        .kind = .state,
        .connection_id = pair.client.receive_id,
        .timestamp_us = 0,
        .timestamp_difference_us = 0,
        .window_size = receive_bytes_max,
        .seq_nr = pair.server.send_next,
        .ack_nr = pair.client.send_base -% 1,
    };
    try pair.client.ingest(try packet.encode(message, &bytes), pair.now_us);
    try std.testing.expectEqual(@as(u32, 0), pair.client.reply_delay_us);
}

fn zero_delay_move(pair: *TestPair, from: *Connection, to: *Connection) !bool {
    pair.now_us += 1000;
    const bytes = (try from.poll(pair.now_us)) orelse return false;
    try from.sent(pair.now_us);
    try to.ingest(bytes, pair.now_us);
    return true;
}

test "uTP connection: absent zero delay feedback keeps a lossless byte stream reliable" {
    var pair = try TestPair.init();
    defer pair.deinit();
    const source: [8 * payload_bytes_default]u8 = @splat(0x46);
    try std.testing.expectEqual(source.len, try pair.client.write(&source, pair.now_us));
    for (0..64) |_| {
        _ = try zero_delay_move(&pair, &pair.client, &pair.server);
        _ = try zero_delay_move(&pair, &pair.server, &pair.client);
        if (pair.client.send_count == 0) break;
    }
    var output: [source.len]u8 = undefined;
    try std.testing.expectEqual(source.len, try pair.server.read(&output));
    try std.testing.expectEqualSlices(u8, &source, &output);
    try std.testing.expectEqual(@as(u32, 2400), pair.client.congestion.window_bytes);
    try std.testing.expectEqual(@as(u32, 0), pair.client.congestion.losses);
    for (pair.client.congestion.history) |entry|
        try std.testing.expectEqual(@as(?u32, null), entry);
    try pair.client.finish(pair.now_us);
    try pair.server.finish(pair.now_us);
    for (0..64) |_| {
        _ = try zero_delay_move(&pair, &pair.client, &pair.server);
        _ = try zero_delay_move(&pair, &pair.server, &pair.client);
        if (pair.client.state == .closed and pair.server.state == .closed) break;
    }
    try std.testing.expectEqual(State.closed, pair.client.state);
    try std.testing.expectEqual(State.closed, pair.server.state);
}

fn acknowledge_probe(pair: *TestPair, bytes: []const u8, sent_at_us: u64) !void {
    const outgoing = try packet.decode(bytes);
    try std.testing.expectEqual(packet.Kind.data, outgoing.kind);
    var buffer: [1500]u8 = undefined;
    const ack: packet.Packet = .{
        .kind = .state,
        .connection_id = pair.client.receive_id,
        .timestamp_us = 0,
        .timestamp_difference_us = 0,
        .window_size = 0,
        .seq_nr = pair.server.send_next,
        .ack_nr = outgoing.seq_nr,
    };
    try pair.client.ingest(try packet.encode(ack, &buffer), sent_at_us + 1000000);
    pair.now_us = sent_at_us + 1000000;
    try std.testing.expectEqual(@as(u32, 10), pair.client.congestion.window_bytes);
    try std.testing.expectEqual(@as(u8, 0), pair.client.send_count);
}

test "uTP connection: persist probes obey fractional credit as well as their minimum spacing" {
    var pair = try TestPair.init();
    defer pair.deinit();
    pair.client.settle_pacing(pair.now_us);
    pair.client.congestion.window_bytes = 10;
    pair.client.congestion.smoothed_rtt_us = 1000000;
    pair.client.congestion.variance_us = 500000;
    pair.client.congestion.rto_us = 3000000;
    pair.client.remote_window = 0;
    pair.client.last_probe_us = pair.now_us;
    const first_us = pair.now_us + zero_window_probe_us;
    const source: [payload_bytes_default]u8 = @splat(0x47);
    for (0..5) |index| {
        _ = try pair.client.write(&source, pair.now_us);
        if (index == 0) {
            try std.testing.expectEqual(@as(?[]const u8, null), try pair.client.poll(first_us - 1));
        } else {
            const previous_us = first_us + (index - 1) * 120000000;
            const probe_at = previous_us + zero_window_probe_us;
            try std.testing.expectEqual(@as(?[]const u8, null), try pair.client.poll(probe_at));
        }
        const send_at = first_us + index * 120000000;
        if (index != 0) {
            try std.testing.expectEqual(@as(?[]const u8, null), try pair.client.poll(send_at - 1));
        }
        const bytes = (try pair.client.poll(send_at)).?;
        try std.testing.expect(pair.client.output_probe);
        try pair.client.sent(send_at);
        const bound = payload_bytes_default + (send_at - first_us) * 10 / 1000000;
        try std.testing.expect(pair.client.payload_bytes_sent <= bound);
        try acknowledge_probe(&pair, bytes, send_at);
        try std.testing.expectEqual(@as(u32, 0), pair.client.congestion.losses);
        try std.testing.expectEqual(@as(u8, 0), pair.client.timeout_rounds);
    }
}

test "uTP connection: SYN and STATE remain free when congestion and remote credits are empty" {
    var pair = try TestPair.init();
    defer pair.deinit();
    pair.client = try Connection.start_client(pair.client.workspace, .{
        .connection_id = 31,
        .seq_nr = 42,
        .now_us = 0,
    });
    pair.client.congestion.window_bytes = 10;
    pair.client.remote_window = 0;
    pair.client.pacing_credit_q32 = 0;
    const syn = (try pair.client.poll(0)).?;
    try std.testing.expectEqual(packet.Kind.syn, (try packet.decode(syn)).kind);
    try pair.client.sent(0);
    pair.server = try Connection.accept(pair.server.workspace, syn, .{
        .seq_nr = 43,
        .now_us = 1000,
    });
    pair.server.congestion.window_bytes = 10;
    pair.server.remote_window = 0;
    pair.server.pacing_credit_q32 = 0;
    const ack = (try pair.server.poll(1000)).?;
    try std.testing.expectEqual(packet.Kind.state, (try packet.decode(ack)).kind);
    try pair.server.sent(1000);
    try std.testing.expectEqual(@as(u64, 0), pair.server.pacing_credit_q32);
    try pair.client.ingest(ack, 2000);
    try std.testing.expectEqual(State.connected, pair.client.state);
}

const WindowAckFixture = struct {
    held: [1500]u8,
    held_length: usize,
    ack: [1500]u8,
    ack_length: usize,
};

fn delay_second_packet(pair: *TestPair, fixture: *WindowAckFixture) !void {
    const source: [2 * payload_bytes_default]u8 = @splat(42);
    try std.testing.expectEqual(source.len, try pair.client.write(&source, pair.now_us));
    const first = (try pair.client.poll(pair.now_us)).?;
    var saved: [1500]u8 = undefined;
    @memcpy(saved[0..first.len], first);
    const first_length = first.len;
    try pair.client.sent(pair.now_us);
    const second = (try pair.client.poll(pair.now_us)).?;
    @memcpy(fixture.held[0..second.len], second);
    fixture.held_length = second.len;
    try pair.client.sent(pair.now_us);
    try pair.server.ingest(saved[0..first_length], pair.now_us + 1000);
    const ack = (try pair.server.poll(pair.now_us + 1000)).?;
    @memcpy(fixture.ack[0..ack.len], ack);
    fixture.ack_length = ack.len;
    try pair.server.sent(pair.now_us + 1000);
    try pair.client.ingest(fixture.ack[0..fixture.ack_length], pair.now_us + 2000);
    pair.now_us += 2000;
}

test "uTP connection: receive window updates never turn two duplicate ACKs into false loss" {
    var pair = try TestPair.init();
    defer pair.deinit();
    var fixture: WindowAckFixture = undefined;
    try delay_second_packet(&pair, &fixture);
    for (0..2) |index| {
        try pair.client.ingest(fixture.ack[0..fixture.ack_length], pair.now_us + index);
    }
    try std.testing.expectEqual(@as(u8, 2), pair.client.duplicate_acks);
    var output: [2 * payload_bytes_default]u8 = undefined;
    for (0..3) |index| {
        pair.now_us += 1000;
        try std.testing.expectEqual(@as(usize, 1), try pair.server.read(output[index..][0..1]));
        pair.server.ack_due = true;
        const update = (try pair.server.poll(pair.now_us)).?;
        try pair.server.sent(pair.now_us);
        try pair.client.ingest(update, pair.now_us + 1);
        try std.testing.expectEqual(@as(u8, 0), pair.client.duplicate_acks);
        try std.testing.expectEqual(@as(u32, 0), pair.client.congestion.losses);
        try std.testing.expect(!pair.client.outgoing(0).resend);
    }
    pair.now_us += 10000;
    try pair.server.ingest(fixture.held[0..fixture.held_length], pair.now_us);
    try std.testing.expect(try pair.move(&pair.server, &pair.client));
    try std.testing.expectEqual(output.len - 3, try pair.server.read(output[3..]));
    const expected: [output.len]u8 = @splat(42);
    try std.testing.expectEqualSlices(u8, &expected, &output);
    try std.testing.expectEqual(@as(u8, 0), pair.client.send_count);
}

test "uTP connection: three identical ACKs with unchanged window still fast retransmit" {
    var pair = try TestPair.init();
    defer pair.deinit();
    var fixture: WindowAckFixture = undefined;
    try delay_second_packet(&pair, &fixture);
    for (0..3) |index| {
        try pair.client.ingest(fixture.ack[0..fixture.ack_length], pair.now_us + index);
    }
    try std.testing.expect(pair.client.outgoing(0).resend);
    try std.testing.expectEqual(@as(u32, 1), pair.client.congestion.losses);
    try std.testing.expectEqual(@as(u8, 0), pair.client.duplicate_acks);
}

test "uTP connection: passive close combines FIN and ACK before eager peer deletion" {
    var pair = try TestPair.init();
    defer pair.deinit();
    pair.server.defer_fin_ack = true;
    try pair.client.finish(pair.now_us);
    try std.testing.expect(try pair.move(&pair.client, &pair.server));
    try std.testing.expect(try pair.move(&pair.server, &pair.client));
    try std.testing.expect(!pair.client.fin_acknowledged);
    try std.testing.expect(pair.server.eof());
    try pair.server.finish(pair.now_us);
    const bytes = (try pair.server.poll(pair.now_us)).?;
    const fin = try packet.decode(bytes);
    try std.testing.expectEqual(packet.Kind.fin, fin.kind);
    try std.testing.expectEqual(pair.client.send_next -% 1, fin.ack_nr);
    try pair.server.sent(pair.now_us);
    try pair.client.ingest(bytes, pair.now_us);
    try std.testing.expect(pair.client.fin_acknowledged);
    try std.testing.expectEqual(State.closed, pair.client.state);
    const ack = (try pair.client.poll(pair.now_us)).?;
    try std.testing.expectEqual(fin.seq_nr, (try packet.decode(ack)).ack_nr);
    try pair.client.sent(pair.now_us);
    try pair.server.ingest(ack, pair.now_us);
    try std.testing.expectEqual(State.closed, pair.server.state);
}

test "uTP connection: passive close waits for application data ACK before queuing FIN" {
    var pair = try TestPair.init();
    defer pair.deinit();
    pair.server.defer_fin_ack = true;
    _ = try pair.server.write("last reply", pair.now_us);
    try pair.client.finish(pair.now_us);
    try std.testing.expect(try pair.move(&pair.client, &pair.server));
    try pair.server.finish(pair.now_us);
    try std.testing.expect(!pair.server.fin_queued);
    try std.testing.expect(try pair.move(&pair.server, &pair.client));
    try std.testing.expect(!pair.client.fin_acknowledged);
    const bytes = (try pair.server.poll(pair.now_us)).?;
    try std.testing.expectEqual(packet.Kind.data, (try packet.decode(bytes)).kind);
    try pair.server.sent(pair.now_us);
    try pair.client.ingest(bytes, pair.now_us);
    try std.testing.expect(!pair.client.fin_acknowledged);
    var output: [16]u8 = undefined;
    const length = try pair.client.read(&output);
    try std.testing.expectEqualStrings("last reply", output[0..length]);
    try std.testing.expect(try pair.move(&pair.client, &pair.server));
    const fin = (try pair.server.poll(pair.now_us)).?;
    try std.testing.expectEqual(packet.Kind.fin, (try packet.decode(fin)).kind);
    try pair.server.sent(pair.now_us);
    try pair.client.ingest(fin, pair.now_us);
    try std.testing.expect(try pair.move(&pair.client, &pair.server));
    try std.testing.expect(pair.server.fin_acknowledged);
}

test "uTP connection: lost passive FIN retries without advancing peer FIN ACK in STATE" {
    var pair = try TestPair.init();
    defer pair.deinit();
    pair.server.defer_fin_ack = true;
    try pair.client.finish(pair.now_us);
    const incoming = (try pair.client.poll(pair.now_us)).?;
    var saved: [packet.header_bytes]u8 = undefined;
    @memcpy(&saved, incoming);
    try pair.client.sent(pair.now_us);
    try pair.server.ingest(&saved, pair.now_us);
    try pair.server.finish(pair.now_us);
    const lost = try packet.decode((try pair.server.poll(pair.now_us)).?);
    try std.testing.expectEqual(packet.Kind.fin, lost.kind);
    try pair.server.sent(pair.now_us);
    pair.now_us += 1000;
    try pair.server.ingest(&saved, pair.now_us);
    const state = (try pair.server.poll(pair.now_us)).?;
    try std.testing.expectEqual(packet.Kind.state, (try packet.decode(state)).kind);
    try pair.server.sent(pair.now_us);
    try pair.client.ingest(state, pair.now_us);
    try std.testing.expect(!pair.client.fin_acknowledged);
    pair.now_us += pair.server.congestion.rto_us + 1000;
    const retried = (try pair.server.poll(pair.now_us)).?;
    const fin = try packet.decode(retried);
    try std.testing.expectEqual(packet.Kind.fin, fin.kind);
    try std.testing.expectEqual(lost.seq_nr, fin.seq_nr);
    try std.testing.expectEqual(lost.ack_nr, fin.ack_nr);
    try pair.server.sent(pair.now_us);
    try pair.client.ingest(retried, pair.now_us);
    try std.testing.expect(try pair.move(&pair.client, &pair.server));
    try std.testing.expect(pair.server.fin_acknowledged);
}

test "uTP connection: passive FIN respects zero window and immutable prepared ACK" {
    var pair = try TestPair.init();
    defer pair.deinit();
    pair.server.defer_fin_ack = true;
    try pair.client.finish(pair.now_us);
    try std.testing.expect(try pair.move(&pair.client, &pair.server));
    const prepared = (try pair.server.poll(pair.now_us)).?;
    var saved: [1500]u8 = undefined;
    @memcpy(saved[0..prepared.len], prepared);
    try std.testing.expectError(error.EngineBusy, pair.server.finish(pair.now_us));
    try std.testing.expectEqualSlices(
        u8,
        saved[0..prepared.len],
        (try pair.server.poll(pair.now_us)).?,
    );
    try pair.server.sent(pair.now_us);
    pair.server.remote_window = 0;
    try pair.server.finish(pair.now_us);
    pair.server.ack_due = true;
    const blocked = (try pair.server.poll(pair.now_us)).?;
    const state = try packet.decode(blocked);
    try std.testing.expectEqual(packet.Kind.state, state.kind);
    try std.testing.expectEqual(pair.server.receive_ack -% 1, state.ack_nr);
    try pair.server.sent(pair.now_us);
    pair.now_us += zero_window_probe_us;
    const probe = try packet.decode((try pair.server.poll(pair.now_us)).?);
    try std.testing.expectEqual(packet.Kind.fin, probe.kind);
    try std.testing.expectEqual(pair.server.receive_ack, probe.ack_nr);
}

test "uTP connection: reorder capacity retains the largest missing peer payload" {
    var pair = try TestPair.init();
    defer pair.deinit();
    const expected = pair.server.receive_ack +% 1;
    const head: [packet.packet_bytes_max - packet.header_bytes]u8 = @splat(0);
    var payload: [payload_bytes_default]u8 = undefined;
    const reorder_count = (receive_bytes_max - head.len) / payload.len + 1;
    var encoded: [packet.packet_bytes_max]u8 = undefined;
    var incoming: packet.Packet = .{
        .kind = .data,
        .connection_id = pair.server.receive_id,
        .timestamp_us = 0,
        .timestamp_difference_us = 0,
        .window_size = receive_bytes_max,
        .seq_nr = expected,
        .ack_nr = pair.server.send_base -% 1,
        .payload = &payload,
    };
    for (0..reorder_count) |index| {
        @memset(&payload, @truncate(index + 1));
        incoming.seq_nr = expected +% @as(u16, @intCast(index + 1));
        pair.now_us += 1;
        try pair.server.ingest(try packet.encode(incoming, &encoded), pair.now_us);
    }
    try std.testing.expectEqual(@as(u32, 0), pair.server.read_length);
    incoming.seq_nr = expected;
    incoming.payload = &head;
    try pair.server.ingest(try packet.encode(incoming, &encoded), pair.now_us);
    var output: [receive_bytes_max]u8 = undefined;
    const count = try pair.server.read(&output);
    try std.testing.expectEqual(head.len + (reorder_count - 1) * payload.len, count);
    try std.testing.expectEqualSlices(u8, &head, output[0..head.len]);
    for (0..reorder_count - 1) |index| {
        for (output[head.len + index * payload.len ..][0..payload.len]) |byte| {
            try std.testing.expectEqual(@as(u8, @truncate(index + 1)), byte);
        }
    }
    try std.testing.expect(pair.server.read_length + pair.server.reorder_bytes <= receive_bytes_max);
    @memset(&payload, @truncate(reorder_count));
    incoming.seq_nr = expected +% @as(u16, @intCast(reorder_count));
    incoming.payload = &payload;
    try pair.server.ingest(try packet.encode(incoming, &encoded), pair.now_us);
    try std.testing.expectEqual(payload.len, try pair.server.read(&output));
    try std.testing.expectEqualSlices(u8, &payload, output[0..payload.len]);
    incoming.kind = .fin;
    incoming.seq_nr +%= 1;
    incoming.payload = &.{};
    try pair.server.ingest(try packet.encode(incoming, &encoded), pair.now_us);
    try std.testing.expect(pair.server.eof());
    try std.testing.expectEqual(@as(u32, receive_bytes_max), pair.server.window());
}

test "uTP connection: SACK FIN waits for earlier DATA acknowledgement" {
    var pair = try TestPair.init();
    defer pair.deinit();
    _ = try pair.client.write("lost data", pair.now_us);
    try pair.client.finish(pair.now_us);
    const dropped = try packet.decode((try pair.client.poll(pair.now_us)).?);
    try std.testing.expectEqual(packet.Kind.data, dropped.kind);
    try pair.client.sent(pair.now_us);
    try std.testing.expect(try pair.move(&pair.client, &pair.server));
    try std.testing.expect(!pair.server.remote_fin);
    try pair.server.finish(pair.now_us);
    try std.testing.expect(try pair.move(&pair.server, &pair.client));
    try std.testing.expect(pair.client.fin_acknowledged);
    try std.testing.expect(pair.client.send_count != 0);
    try std.testing.expect(!pair.client.outbound_finished());
    try std.testing.expectEqual(State.closing, pair.client.state);
    try std.testing.expect(try pair.move(&pair.client, &pair.server));
    pair.now_us += pair.client.congestion.rto_us + 1;
    try std.testing.expect(try pair.move(&pair.client, &pair.server));
    try std.testing.expect(try pair.move(&pair.server, &pair.client));
    var output: [9]u8 = undefined;
    try std.testing.expectEqual(output.len, try pair.server.read(&output));
    try std.testing.expectEqualStrings("lost data", &output);
    try std.testing.expect(pair.client.outbound_finished());
    try std.testing.expectEqual(State.closed, pair.client.state);
    try std.testing.expect(pair.server.eof());
}

test "uTP connection: consecutive writes fill one unsent DATA tail" {
    var pair = try TestPair.init();
    defer pair.deinit();
    try std.testing.expectEqual(@as(usize, 1), try pair.client.write("a", pair.now_us));
    try std.testing.expectEqual(@as(usize, 2), try pair.client.write("bc", pair.now_us));
    try std.testing.expectEqual(@as(u8, 1), pair.client.send_count);
    try std.testing.expect(try pair.move(&pair.client, &pair.server));
    var output: [3]u8 = undefined;
    try std.testing.expectEqual(output.len, try pair.server.read(&output));
    try std.testing.expectEqualStrings("abc", &output);
    try std.testing.expect(try pair.move(&pair.server, &pair.client));
    try std.testing.expectEqual(@as(u8, 0), pair.client.send_count);
}

test "uTP connection: full queue accepts bytes in its unsent partial tail" {
    var pair = try TestPair.init();
    defer pair.deinit();
    const source: [send_slots_max * payload_bytes_default - 10]u8 = @splat(0x36);
    try std.testing.expectEqual(source.len, try pair.client.write(&source, pair.now_us));
    try std.testing.expectEqual(@as(u16, send_slots_max), pair.client.send_count);
    try std.testing.expectEqual(@as(usize, 10), try pair.client.write("0123456789", pair.now_us));
    try std.testing.expectEqual(@as(u16, send_slots_max), pair.client.send_count);
    const tail = pair.client.outgoing(send_slots_max - 1);
    try std.testing.expectEqual(payload_bytes_default, tail.length);
    const tail_bytes = pair.client.outgoing_payload(tail)[tail.length - 10 .. tail.length];
    try std.testing.expectEqualStrings("0123456789", tail_bytes);
    try std.testing.expectEqual(@as(usize, 0), try pair.client.write("x", pair.now_us));
    try std.testing.expectEqual(@as(u32, 0), pair.client.in_flight());
}

test "uTP connection: transmitted DATA cannot absorb later application writes" {
    var pair = try TestPair.init();
    defer pair.deinit();
    _ = try pair.client.write("a", pair.now_us);
    try std.testing.expect(try pair.move(&pair.client, &pair.server));
    _ = try pair.client.write("bc", pair.now_us);
    try std.testing.expectEqual(@as(u8, 2), pair.client.send_count);
    try std.testing.expectEqual(@as(u16, 1), pair.client.outgoing(0).length);
    try std.testing.expect(try pair.move(&pair.client, &pair.server));
    var output: [3]u8 = undefined;
    try std.testing.expectEqual(output.len, try pair.server.read(&output));
    try std.testing.expectEqualStrings("abc", &output);
}

test "uTP connection: unsent tail coalescing preserves wrapped packet sequences" {
    var pair = try TestPair.init();
    defer pair.deinit();
    const source: [payload_bytes_default + 1]u8 = @splat(0x41);
    _ = try pair.client.write(&source, pair.now_us);
    _ = try pair.client.write("B", pair.now_us);
    try std.testing.expectEqual(@as(u8, 2), pair.client.send_count);
    try std.testing.expectEqual(@as(u16, 65535), pair.client.outgoing(0).seq_nr);
    try std.testing.expectEqual(@as(u16, 0), pair.client.outgoing(1).seq_nr);
    pair.client.congestion.window_bytes = 4 * payload_bytes_default;
    try std.testing.expect(try pair.move(&pair.client, &pair.server));
    try std.testing.expect(try pair.move(&pair.client, &pair.server));
    var output: [source.len + 1]u8 = undefined;
    try std.testing.expectEqual(output.len, try pair.server.read(&output));
    try std.testing.expectEqualSlices(u8, &source, output[0..source.len]);
    try std.testing.expectEqual(@as(u8, 'B'), output[source.len]);
}

test "uTP connection: coalescing follows confirmed MTU and retains queued probe bytes" {
    var pair = try TestPair.init();
    defer pair.deinit();
    pair.client.path_mtu = .init(.{ .enabled = true, .now_us = pair.now_us });
    pair.client.congestion.window_bytes = congestion.window_bytes_max;
    const probe: [956]u8 = @splat(0x31);
    _ = try pair.client.write(&probe, pair.now_us);
    _ = try pair.client.write("b", pair.now_us);
    _ = try pair.client.write("c", pair.now_us);
    try std.testing.expectEqual(@as(u8, 2), pair.client.send_count);
    try std.testing.expectEqual(@as(u16, 956), pair.client.outgoing(0).length);
    const queued = pair.client.outgoing_payload(pair.client.outgoing(0));
    try std.testing.expectEqualSlices(u8, &probe, queued[0..probe.len]);
    try std.testing.expect(try pair.move(&pair.client, &pair.server));
    try std.testing.expect(try pair.move(&pair.server, &pair.client));
    try std.testing.expectEqual(@as(u16, 956), pair.client.path_mtu.floor_payload_bytes);
    const tail: [1000]u8 = @splat(0x32);
    _ = try pair.client.write(&tail, pair.now_us);
    try std.testing.expectEqual(@as(u8, 2), pair.client.send_count);
    try std.testing.expectEqual(@as(u16, 956), pair.client.outgoing(0).length);
    try std.testing.expectEqual(@as(u16, 46), pair.client.outgoing(1).length);
    try std.testing.expect(try pair.move(&pair.client, &pair.server));
    try std.testing.expect(try pair.move(&pair.client, &pair.server));
    var output: [probe.len + 2 + tail.len]u8 = undefined;
    try std.testing.expectEqual(output.len, try pair.server.read(&output));
    try std.testing.expectEqualSlices(u8, &probe, output[0..probe.len]);
    try std.testing.expectEqualStrings("bc", output[probe.len..][0..2]);
    try std.testing.expectEqualSlices(u8, &tail, output[probe.len + 2 ..]);
}

fn expect_packet_caches(connection: *Connection) !void {
    var expected_flight_bytes: u32 = 0;
    for (0..connection.send_count) |offset| {
        const entry = connection.outgoing(offset);
        if (entry.fast_resend_pending) {
            try std.testing.expect(entry.resend and entry.fast_retransmitted);
            try std.testing.expect(!entry.acknowledged and entry.transmissions != 0);
        }
        if (entry.transmissions != 0 and !entry.acknowledged and !entry.resend)
            expected_flight_bytes += @max(entry.length, 1);
    }
    var expected_sack: [IncomingSlots.sack_bytes_max]u8 = @splat(0);
    var sack_len: usize = 0;
    var reorder_bytes: u32 = 0;
    for (&connection.workspace.incoming, 0..) |*entry, index| {
        if (!connection.incoming_active(@intCast(index))) continue;
        try std.testing.expectEqual(index, entry.seq_nr % slots_max);
        try std.testing.expect(entry.seq_nr -% (connection.receive_ack +% 1) < slots_max);
        reorder_bytes += entry.length;
        const offset = entry.seq_nr -% (connection.receive_ack +% 2);
        if (offset >= expected_sack.len * 8) continue;
        expected_sack[offset / 8] |= @as(u8, 1) << @intCast(offset % 8);
        sack_len = @max(sack_len, (offset / 64 + 1) * 8);
    }
    try std.testing.expectEqual(expected_flight_bytes, connection.in_flight_bytes);
    try std.testing.expectEqual(reorder_bytes, connection.reorder_bytes);
    var actual_sack: [IncomingSlots.sack_bytes_max]u8 = undefined;
    try std.testing.expectEqualSlices(
        u8,
        expected_sack[0..sack_len],
        connection.selective_ack(&actual_sack),
    );
}

test "uTP connection: cached flight charges real sends and refunds retransmissions once" {
    var pair = try TestPair.init();
    defer pair.deinit();
    _ = try pair.client.write("abc", pair.now_us);
    _ = (try pair.client.poll(pair.now_us)).?;
    try std.testing.expectEqual(@as(u32, 0), pair.client.in_flight());
    try expect_packet_caches(&pair.client);
    try pair.client.sent(pair.now_us);
    try std.testing.expectEqual(@as(u32, 3), pair.client.in_flight());
    pair.now_us += pair.client.congestion.rto_us + 1;
    try pair.client.tick(pair.now_us);
    try std.testing.expectEqual(@as(u32, 0), pair.client.in_flight());
    try expect_packet_caches(&pair.client);
    try std.testing.expect(try pair.move(&pair.client, &pair.server));
    try std.testing.expectEqual(@as(u32, 3), pair.client.in_flight());
    try std.testing.expect(try pair.move(&pair.server, &pair.client));
    try std.testing.expectEqual(@as(u32, 0), pair.client.in_flight());
    try pair.client.finish(pair.now_us);
    _ = (try pair.client.poll(pair.now_us)).?;
    try std.testing.expectEqual(@as(u32, 0), pair.client.in_flight());
    try pair.client.sent(pair.now_us);
    try std.testing.expectEqual(@as(u32, 1), pair.client.in_flight());
    try expect_packet_caches(&pair.client);
}

test "uTP connection: late ACK of resend pending data cannot refund flight twice" {
    var pair = try TestPair.init();
    defer pair.deinit();
    _ = try pair.client.write("late", pair.now_us);
    try std.testing.expect(try pair.move(&pair.client, &pair.server));
    var ack: [1500]u8 = undefined;
    const response = (try pair.server.poll(pair.now_us)).?;
    @memcpy(ack[0..response.len], response);
    const length = response.len;
    try pair.server.sent(pair.now_us);
    pair.now_us += pair.client.congestion.rto_us + 1;
    try pair.client.tick(pair.now_us);
    try std.testing.expectEqual(@as(u32, 0), pair.client.in_flight());
    try pair.client.ingest(ack[0..length], pair.now_us);
    try pair.client.ingest(ack[0..length], pair.now_us);
    try std.testing.expectEqual(@as(u32, 0), pair.client.in_flight());
    try std.testing.expectEqual(@as(u8, 0), pair.client.send_count);
    try expect_packet_caches(&pair.client);
}

test "uTP connection: cached SACK retains an empty FIN through sequence rollover" {
    var pair = try TestPair.init();
    defer pair.deinit();
    var bytes: [1500]u8 = undefined;
    var message: packet.Packet = .{
        .kind = .fin,
        .connection_id = pair.server.receive_id,
        .timestamp_us = 0,
        .timestamp_difference_us = 0,
        .window_size = receive_bytes_max,
        .seq_nr = pair.server.receive_ack +% 2,
        .ack_nr = pair.server.send_base -% 1,
    };
    try pair.server.ingest(try packet.encode(message, &bytes), pair.now_us);
    try std.testing.expectEqual(@as(u32, 0), pair.server.reorder_bytes);
    var sack: [8]u8 = @splat(0);
    const expected_sack: [8]u8 = .{ 1, 0, 0, 0, 0, 0, 0, 0 };
    try std.testing.expectEqualSlices(u8, &expected_sack, pair.server.selective_ack(&sack));
    try std.testing.expect(!pair.server.remote_fin);
    try expect_packet_caches(&pair.server);
    bytes[0] = 1;
    try std.testing.expectError(
        error.InvalidPayload,
        pair.server.ingest(bytes[0..20], pair.now_us),
    );
    try expect_packet_caches(&pair.server);
    message.kind = .data;
    message.seq_nr = pair.server.receive_ack +% 1;
    message.payload = "x";
    try pair.server.ingest(try packet.encode(message, &bytes), pair.now_us);
    try expect_packet_caches(&pair.server);
    try std.testing.expectEqual(@as(u16, 0), pair.server.incoming_slots.count);
    var output: [1]u8 = undefined;
    try std.testing.expectEqual(output.len, try pair.server.read(&output));
    try std.testing.expectEqualStrings("x", &output);
    try std.testing.expect(pair.server.eof());
    try std.testing.expectEqual(@as(usize, 0), pair.server.selective_ack(&sack).len);
}

test "uTP connection: cached SACK matches every slot rotation and its highest valid bit" {
    for (0..slots_max) |rotation| {
        var pair = try TestPair.init();
        defer pair.deinit();
        pair.server.receive_ack = 65472 +% @as(u16, @intCast(rotation));
        var bytes: [1500]u8 = undefined;
        for ([_]u16{ 2, 17, 65 }) |distance| {
            const message: packet.Packet = .{
                .kind = .data,
                .connection_id = pair.server.receive_id,
                .timestamp_us = 0,
                .timestamp_difference_us = 0,
                .window_size = receive_bytes_max,
                .seq_nr = pair.server.receive_ack +% distance,
                .ack_nr = pair.server.send_base -% 1,
                .payload = "x",
            };
            try pair.server.ingest(try packet.encode(message, &bytes), pair.now_us);
            try pair.server.ingest(try packet.encode(message, &bytes), pair.now_us);
            try expect_packet_caches(&pair.server);
        }
        var sack: [8]u8 = @splat(0);
        const expected_sack: [8]u8 = .{ 1, 128, 0, 0, 0, 0, 0, 128 };
        try std.testing.expectEqualSlices(u8, &expected_sack, pair.server.selective_ack(&sack));
    }
}

test "uTP connection: packets beyond the SACK view remain buffered through gap promotion" {
    var pair = try TestPair.init();
    defer pair.deinit();
    const initial_ack = pair.server.receive_ack;
    var bytes: [1500]u8 = undefined;
    var message: packet.Packet = .{
        .kind = .data,
        .connection_id = pair.server.receive_id,
        .timestamp_us = 0,
        .timestamp_difference_us = 0,
        .window_size = receive_bytes_max,
        .seq_nr = initial_ack +% 66,
        .ack_nr = pair.server.send_base -% 1,
        .payload = "x",
    };
    try pair.server.ingest(try packet.encode(message, &bytes), pair.now_us);
    try std.testing.expectEqual(@as(u32, 1), pair.server.reorder_bytes);
    var sack: [8]u8 = @splat(0);
    try std.testing.expectEqual(@as(usize, 0), pair.server.selective_ack(&sack).len);
    try expect_packet_caches(&pair.server);
    for (1..66) |distance| {
        message.seq_nr = initial_ack +% @as(u16, @intCast(distance));
        try pair.server.ingest(try packet.encode(message, &bytes), pair.now_us);
        try expect_packet_caches(&pair.server);
    }
    try std.testing.expectEqual(initial_ack +% 66, pair.server.receive_ack);
    try std.testing.expectEqual(@as(u32, 0), pair.server.reorder_bytes);
    var output: [66]u8 = undefined;
    try std.testing.expectEqual(output.len, try pair.server.read(&output));
    const expected: [66]u8 = @splat('x');
    try std.testing.expectEqualSlices(u8, &expected, &output);
    try expect_packet_caches(&pair.server);
}

test "uTP connection: receive credit and ring wrap exceed the 16 bit byte range" {
    var pair = try TestPair.init();
    defer pair.deinit();
    try std.testing.expect(receive_bytes_max > std.math.maxInt(u16));
    const payload: [payload_bytes_default]u8 = @splat('e');
    var bytes: [1500]u8 = undefined;
    for (0..2) |_| {
        var admitted_bytes: usize = 0;
        while (admitted_bytes < receive_bytes_max) {
            const count = @min(payload.len, receive_bytes_max - admitted_bytes);
            const message: packet.Packet = .{
                .kind = .data,
                .connection_id = pair.server.receive_id,
                .timestamp_us = 0,
                .timestamp_difference_us = 0,
                .window_size = receive_bytes_max,
                .seq_nr = pair.server.receive_ack +% 1,
                .ack_nr = pair.server.send_base -% 1,
                .payload = payload[0..count],
            };
            try pair.server.ingest(try packet.encode(message, &bytes), pair.now_us);
            admitted_bytes += count;
            try expect_packet_caches(&pair.server);
        }
        try std.testing.expectEqual(@as(u32, receive_bytes_max), pair.server.read_length);
        try std.testing.expectEqual(@as(u32, 0), pair.server.window());
        var drained_bytes: usize = 0;
        var output: [4096]u8 = undefined;
        while (drained_bytes < receive_bytes_max) {
            const count = try pair.server.read(&output);
            try std.testing.expect(count != 0);
            for (output[0..count]) |byte| try std.testing.expectEqual(@as(u8, 'e'), byte);
            drained_bytes += count;
        }
        try std.testing.expectEqual(@as(u32, receive_bytes_max), pair.server.window());
        try std.testing.expectEqual(@as(u32, 0), pair.server.read_start);
        try expect_packet_caches(&pair.server);
    }
}

test "uTP connection: periodic loss drains a sustained stream beyond the packet banks" {
    var pair = try TestPair.init();
    defer pair.deinit();
    pair.client.path_mtu = .init(.{ .enabled = true, .now_us = pair.now_us });
    const source = try std.testing.allocator.alloc(u8, 8 * 1024 * 1024);
    defer std.testing.allocator.free(source);
    for (source, 0..) |*byte, index| byte.* = @truncate(index * 37 + index / 101);
    var accepted_bytes: usize = 0;
    var received_bytes: usize = 0;
    var data_ordinal: usize = 0;
    var output: [8192]u8 = undefined;
    for (0..32768) |_| {
        pair.now_us += 1000;
        if (accepted_bytes < source.len) {
            accepted_bytes += try pair.client.write(source[accepted_bytes..], pair.now_us);
        } else if (!pair.client.finish_requested) try pair.client.finish(pair.now_us);
        for (0..8) |_| {
            if (!try periodic_loss_move(&pair, &data_ordinal)) break;
        }
        _ = try pair.move(&pair.server, &pair.client);
        const count = try pair.server.read(&output);
        try std.testing.expect(received_bytes + count <= source.len);
        try std.testing.expectEqualSlices(u8, source[received_bytes..][0..count], output[0..count]);
        received_bytes += count;
        if (received_bytes == source.len and !pair.server.finish_requested)
            try pair.server.finish(pair.now_us);
        if (pair.client.state == .closed and pair.server.state == .closed) {
            try std.testing.expectEqual(source.len, accepted_bytes);
            try std.testing.expectEqual(source.len, received_bytes);
            try std.testing.expect(data_ordinal >= 100);
            return;
        }
    }
    return error.PeriodicLossProgressStalled;
}

fn periodic_loss_move(pair: *TestPair, data_ordinal: *usize) !bool {
    pair.now_us += 100;
    const bytes = (try pair.client.poll(pair.now_us)) orelse return false;
    const message = try packet.decode(bytes);
    try expect_packet_caches(&pair.client);
    try pair.client.sent(pair.now_us);
    try expect_packet_caches(&pair.client);
    if (message.kind == .data) {
        data_ordinal.* += 1;
        if (data_ordinal.* % 100 == 0) return true;
    }
    pair.now_us += 100;
    try pair.server.ingest(bytes, pair.now_us);
    try expect_packet_caches(&pair.server);
    return true;
}

test "uTP connection: compact native SACK preserves cumulative and selective ACKs" {
    var pair = try TestPair.init();
    defer pair.deinit();
    pair.client.congestion.window_bytes = congestion.window_bytes_max;
    const first = pair.client.send_base;
    const source: [3 * payload_bytes_default]u8 = @splat('q');
    try std.testing.expectEqual(source.len, try pair.client.write(&source, pair.now_us));
    for (0..3) |_| {
        _ = (try pair.client.poll(pair.now_us)).?;
        try pair.client.sent(pair.now_us);
    }
    var bytes: [1500]u8 = undefined;
    const ack: packet.Packet = .{
        .kind = .state,
        .connection_id = pair.client.receive_id,
        .timestamp_us = 0,
        .timestamp_difference_us = 1,
        .window_size = receive_bytes_max,
        .seq_nr = pair.server.send_next,
        .ack_nr = first,
        .sack = "\x01\x00\x00\x00",
    };
    _ = try packet.encode(ack, &bytes);
    bytes[21] = 1;
    try pair.client.ingest(bytes[0..23], pair.now_us);
    try std.testing.expectEqual(@as(u8, 2), pair.client.send_count);
    try std.testing.expect(!pair.client.outgoing(0).acknowledged);
    try std.testing.expect(pair.client.outgoing(1).acknowledged);
    try std.testing.expectEqual(@as(u32, payload_bytes_default), pair.client.in_flight());
    try expect_packet_caches(&pair.client);
}

test "uTP connection: full outbound bank acknowledges 256 slots across sequence rollover" {
    var pair = try TestPair.init();
    defer pair.deinit();
    const source: [send_slots_max * payload_bytes_default]u8 = @splat('s');
    try std.testing.expectEqual(source.len, try pair.client.write(&source, pair.now_us));
    try std.testing.expectEqual(@as(u16, send_slots_max), pair.client.send_count);
    try std.testing.expectEqual(@as(usize, 0), try pair.client.write("x", pair.now_us));
    pair.client.remote_window = source.len;
    pair.client.congestion.window_bytes = congestion.window_bytes_max;
    for (0..send_slots_max) |_| {
        _ = (try pair.client.poll(pair.now_us)).?;
        try pair.client.sent(pair.now_us);
        try expect_packet_caches(&pair.client);
    }
    var bytes: [1500]u8 = undefined;
    const ack: packet.Packet = .{
        .kind = .state,
        .connection_id = pair.client.receive_id,
        .timestamp_us = 0,
        .timestamp_difference_us = 1,
        .window_size = receive_bytes_max,
        .seq_nr = pair.server.send_next,
        .ack_nr = pair.client.send_next -% 1,
    };
    try pair.client.ingest(try packet.encode(ack, &bytes), pair.now_us);
    try std.testing.expectEqual(@as(u16, 0), pair.client.send_count);
    try std.testing.expectEqual(@as(u32, 0), pair.client.in_flight());
    try expect_packet_caches(&pair.client);
}

test "uTP connection: fast recovery sends the detected hole before reduced window timeout" {
    var pair = try TestPair.init();
    defer pair.deinit();
    const source: [2 * payload_bytes_default]u8 = @splat(0x41);
    _ = try pair.client.write(&source, pair.now_us);
    for (0..2) |_| {
        _ = (try pair.client.poll(pair.now_us)).?;
        try pair.client.sent(pair.now_us);
    }
    var encoded: [packet.packet_bytes_max]u8 = undefined;
    const ack = try packet.encode(.{
        .kind = .state,
        .connection_id = pair.client.receive_id,
        .timestamp_us = @truncate(pair.now_us),
        .timestamp_difference_us = 0,
        .window_size = receive_bytes_max,
        .seq_nr = pair.server.send_next,
        .ack_nr = pair.server.receive_ack,
    }, &encoded);
    for (0..3) |_| try pair.client.ingest(ack, pair.now_us);
    try std.testing.expect(pair.client.outgoing(0).resend);
    pair.client.remote_window = 0;
    try std.testing.expectEqual(@as(?[]const u8, null), try pair.client.poll(pair.now_us));
    pair.client.remote_window = receive_bytes_max;
    try std.testing.expectEqual(
        pair.now_us,
        try pair.client.wait_deadline(pair.now_us, pair.now_us + 1000000),
    );
    const retransmit = (try pair.client.poll(pair.now_us)) orelse return error.FastRecoveryStalled;
    try std.testing.expectEqual(pair.client.send_base, (try packet.decode(retransmit)).seq_nr);
    try pair.client.sent(pair.now_us);
    try std.testing.expectEqual(@as(u8, 2), pair.client.outgoing(0).transmissions);
    try std.testing.expect(!pair.client.outgoing(0).fast_resend_pending);
    try std.testing.expectEqual(@as(?[]const u8, null), try pair.client.poll(pair.now_us));
    try expect_packet_caches(&pair.client);
}

test "uTP connection: fast recovery preserves pacing when its reduced window is below one packet" {
    var pair = try TestPair.init();
    defer pair.deinit();
    const source: [2 * payload_bytes_default]u8 = @splat(0x41);
    _ = try pair.client.write(&source, pair.now_us);
    for (0..2) |_| {
        _ = (try pair.client.poll(pair.now_us)).?;
        try pair.client.sent(pair.now_us);
    }
    var encoded: [packet.packet_bytes_max]u8 = undefined;
    const ack = try packet.encode(.{
        .kind = .state,
        .connection_id = pair.client.receive_id,
        .timestamp_us = @truncate(pair.now_us),
        .timestamp_difference_us = 0,
        .window_size = receive_bytes_max,
        .seq_nr = pair.server.send_next,
        .ack_nr = pair.server.receive_ack,
    }, &encoded);
    for (0..3) |_| try pair.client.ingest(ack, pair.now_us);
    try std.testing.expect(pair.client.outgoing(0).resend);
    pair.client.remote_window = 0;
    try std.testing.expectEqual(@as(?[]const u8, null), try pair.client.poll(pair.now_us));
    pair.client.remote_window = receive_bytes_max;
    pair.client.congestion.window_bytes = 10;
    pair.client.congestion.smoothed_rtt_us = 1000;
    pair.client.pacing_credit_q32 = 0;
    pair.client.pacing_updated_us = pair.now_us;
    try std.testing.expectEqual(@as(?[]const u8, null), try pair.client.poll(pair.now_us));
    const paced_us = try pair.client.wait_deadline(pair.now_us, pair.now_us + 1000000);
    try std.testing.expect(paced_us > pair.now_us);
    try std.testing.expect(paced_us < pair.now_us + pair.client.congestion.rto_us);
    pair.now_us = paced_us;
    try std.testing.expectEqual(
        pair.now_us,
        try pair.client.wait_deadline(pair.now_us, pair.now_us + 1000000),
    );
    const retransmit = (try pair.client.poll(pair.now_us)) orelse return error.FastRecoveryStalled;
    try std.testing.expectEqual(pair.client.send_base, (try packet.decode(retransmit)).seq_nr);
    try pair.client.sent(pair.now_us);
    try std.testing.expectEqual(@as(u8, 2), pair.client.outgoing(0).transmissions);
    try std.testing.expect(!pair.client.outgoing(0).fast_resend_pending);
    try std.testing.expectEqual(@as(?[]const u8, null), try pair.client.poll(pair.now_us));
    try expect_packet_caches(&pair.client);
}

test "uTP connection: minimum reader quantum retains both boundary fuzz seeds" {
    for ([_]u32{ fuzz_window_bytes, receive_bytes_max }) |window_bytes| {
        try test_ack_batches(.{
            .batch_max = 6,
            .ack_drop_at = 0,
            .quantum = 256,
            .period = 4,
            .seed = 3235947692226036559,
            .window_bytes = window_bytes,
        });
        try test_ack_batches(.{
            .batch_max = 6,
            .ack_drop_at = 4,
            .quantum = 256,
            .period = 4,
            .seed = 11459788187815934609,
            .window_bytes = window_bytes,
        });
    }
}

const PassiveLoss = enum { none, fin, ack };

fn test_passive_confirmation(loss: PassiveLoss) !void {
    var pair = try TestPair.init();
    defer pair.deinit();
    try pair.server.finish(pair.now_us);
    try std.testing.expect(try pair.move(&pair.server, &pair.client));
    try pair.client.finish(pair.now_us);
    var fin_sequence: ?u16 = null;
    for (0..8) |_| {
        const encoded = (try pair.client.poll(pair.now_us)) orelse break;
        const message = try packet.decode(encoded);
        try pair.client.sent(pair.now_us);
        if (message.kind == .fin) {
            try std.testing.expectEqual(pair.server.send_next -% 1, message.ack_nr);
            fin_sequence = message.seq_nr;
            if (loss != .fin) try pair.server.ingest(encoded, pair.now_us);
            break;
        }
        try pair.server.ingest(encoded, pair.now_us);
    }
    try std.testing.expect(fin_sequence != null);
    try std.testing.expect(pair.client.fin_acknowledges_remote);
    try std.testing.expect(!pair.client.close_confirmed());
    if (loss == .ack) {
        const ack = (try pair.server.poll(pair.now_us)) orelse return error.MissingFinAck;
        try std.testing.expectEqual(fin_sequence.?, (try packet.decode(ack)).ack_nr);
        try pair.server.sent(pair.now_us);
    }
    if (loss != .none) {
        pair.now_us += pair.client.congestion.rto_us + 1;
        const resent = (try pair.client.poll(pair.now_us)) orelse return error.MissingFin;
        try std.testing.expectEqual(packet.Kind.fin, (try packet.decode(resent)).kind);
        try pair.client.sent(pair.now_us);
        try std.testing.expect(pair.client.fin_acknowledges_remote);
        try pair.server.ingest(resent, pair.now_us);
    }
    try std.testing.expect(try pair.move(&pair.server, &pair.client));
    try std.testing.expect(pair.client.close_confirmed());
    try std.testing.expect(!pair.server.close_confirmed());
}

test "uTP connection: passive FIN confirmation survives lost FIN and lost acknowledgement" {
    for ([_]PassiveLoss{ .none, .fin, .ack }) |loss| try test_passive_confirmation(loss);
}

test "uTP connection: simultaneous FINs retain final acknowledgement grace" {
    var pair = try TestPair.init();
    defer pair.deinit();
    try pair.client.finish(pair.now_us);
    try pair.server.finish(pair.now_us);
    const client_fin = (try pair.client.poll(pair.now_us)) orelse return error.MissingFin;
    const server_fin = (try pair.server.poll(pair.now_us)) orelse return error.MissingFin;
    try std.testing.expectEqual(packet.Kind.fin, (try packet.decode(client_fin)).kind);
    try std.testing.expectEqual(packet.Kind.fin, (try packet.decode(server_fin)).kind);
    try pair.client.sent(pair.now_us);
    try pair.server.sent(pair.now_us);
    try pair.client.ingest(server_fin, pair.now_us);
    try pair.server.ingest(client_fin, pair.now_us);
    try pair.cycle();
    try std.testing.expectEqual(State.closed, pair.client.state);
    try std.testing.expectEqual(State.closed, pair.server.state);
    try std.testing.expect(!pair.client.close_confirmed());
    try std.testing.expect(!pair.server.close_confirmed());
}

test "uTP connection: active FIN retransmission cannot acquire passive close confirmation" {
    var pair = try TestPair.init();
    defer pair.deinit();
    try pair.client.finish(pair.now_us);
    const first = (try pair.client.poll(pair.now_us)) orelse return error.MissingFin;
    const fin_sequence = (try packet.decode(first)).seq_nr;
    try pair.client.sent(pair.now_us);
    var bytes: [1500]u8 = undefined;
    var remote: packet.Packet = .{
        .kind = .fin,
        .connection_id = pair.client.receive_id,
        .timestamp_us = 0,
        .timestamp_difference_us = 0,
        .window_size = receive_bytes_max,
        .seq_nr = pair.client.receive_ack +% 1,
        .ack_nr = fin_sequence -% 1,
    };
    try pair.client.ingest(try packet.encode(remote, &bytes), pair.now_us);
    const ack = (try pair.client.poll(pair.now_us)) orelse return error.MissingFinAck;
    try std.testing.expectEqual(packet.Kind.state, (try packet.decode(ack)).kind);
    try pair.client.sent(pair.now_us);
    pair.now_us += pair.client.congestion.rto_us + 1;
    const resent = (try pair.client.poll(pair.now_us)) orelse return error.MissingFin;
    try std.testing.expectEqual(packet.Kind.fin, (try packet.decode(resent)).kind);
    try pair.client.sent(pair.now_us);
    try std.testing.expect(!pair.client.fin_acknowledges_remote);
    remote.kind = .state;
    remote.ack_nr = fin_sequence;
    try pair.client.ingest(try packet.encode(remote, &bytes), pair.now_us);
    try std.testing.expectEqual(State.closed, pair.client.state);
    try std.testing.expect(!pair.client.close_confirmed());
}
