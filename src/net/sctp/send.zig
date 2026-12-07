const std = @import("std");
const packet = @import("packet.zig");
const chunks = @import("chunks.zig");
const reconfiguration = @import("reconfiguration.zig");

pub const chunks_max = 64;
pub const streams_max = 32;
pub const message_bytes_max = 65536;
pub const mtu_bytes_max = 1200;
pub const queue_bytes_max = message_bytes_max;
pub const Workspace = struct { bytes: [queue_bytes_max]u8 };
pub const Options = struct {
    initial_tsn: u32,
    streams: u16,
    receiver_window_bytes: u32,
    now_ms: u64,
    mtu_bytes: u16 = 1160,
    timeout_ms: u32 = 120000,
    ipv6: bool = false,
};
pub const Message = struct {
    bytes: []const u8,
    stream: u16,
    ppid: u32,
    unordered: bool = false,
};
pub const Acknowledgement = struct { chunk: packet.Input, now_ms: u64 };
pub const AckResult = enum { applied, stale, completed };
const State = enum { unsent, flight, retry, gap, cumulative };
const Fragment = struct {
    offset: u32 = 0,
    length: u16 = 0,
    stream: u16 = 0,
    sequence: u16 = 0,
    ppid: u32 = 0,
    flags: u8 = 0,
    state: State = .unsent,
    transmissions: u8 = 0,
    misses: u8 = 0,
    fast_done: bool = false,
    credited: bool = false,
    probe: bool = false,
    sent_ms: u64 = 0,
    ack_serial: u32 = 0,
};

pub const Sender = struct {
    workspace: *Workspace,
    options: Options,
    fragments: [chunks_max]Fragment = @splat(.{}),
    sequences: [streams_max]u16 = @splat(0),
    count: u8 = 0,
    queued_bytes: u32 = 0,
    first_tsn: u32,
    next_tsn: u32,
    highest_sent: u32,
    cumulative_tsn: u32,
    receiver_window_bytes: u32,
    cwnd_bytes: u32,
    ssthresh_bytes: u32 = std.math.maxInt(u32),
    partial_bytes_acked: u32 = 0,
    rto_ms: u32 = 1000,
    srtt_ms: ?u32 = null,
    rttvar_ms: u32 = 0,
    sample_tsn: ?u32 = null,
    sample_sent_ms: u64 = 0,
    timer_ms: ?u64 = null,
    probe_at_ms: u64,
    last_ms: u64,
    last_sent_ms: u64,
    deadline_ms: u64,
    fast_exit_tsn: ?u32 = null,
    fast_permit: bool = false,
    burst_ms: u64,
    burst_count: u8 = 0,
    sent: u32 = 0,
    retransmitted: u32 = 0,
    acknowledged: u32 = 0,
    timeout_errors: u8 = 0,
    failure: ?anyerror = null,

    pub fn init(workspace: *Workspace, options: Options) !Sender {
        if (options.streams == 0 or options.streams > streams_max)
            return error.SctpInvalidStreamCount;
        if (options.mtu_bytes < 1052 or options.mtu_bytes > mtu_bytes_max or
            options.mtu_bytes % 4 != 0) return error.SctpInvalidMtu;
        if (options.timeout_ms == 0 or options.timeout_ms > 3600000)
            return error.SctpInvalidTimeout;
        if (options.now_ms > std.math.maxInt(u64) - 3600000) return error.SctpClockOverflow;
        @memset(&workspace.bytes, 0);
        return .{
            .workspace = workspace,
            .options = options,
            .first_tsn = options.initial_tsn,
            .next_tsn = options.initial_tsn,
            .highest_sent = options.initial_tsn -% 1,
            .cumulative_tsn = options.initial_tsn -% 1,
            .receiver_window_bytes = options.receiver_window_bytes,
            .cwnd_bytes = initial_cwnd(options),
            .last_ms = options.now_ms,
            .last_sent_ms = options.now_ms,
            .deadline_ms = options.now_ms + options.timeout_ms,
            .probe_at_ms = options.now_ms + 1000,
            .burst_ms = options.now_ms,
        };
    }

    pub fn enqueue(self: *Sender, message: Message, now_ms: u64) !void {
        try self.advance(now_ms);
        try self.check_buffer(message.bytes);
        if (message.bytes.len == 0) return error.SctpEmptyData;
        if (message.bytes.len > message_bytes_max) return error.SctpMessageTooLarge;
        if (message.stream >= self.options.streams) return error.SctpInvalidStream;
        const size = self.payload_bytes_max();
        const count = std.math.divCeil(usize, message.bytes.len, size) catch
            return error.SctpMessageTooLarge;
        if (count > chunks_max - self.count or
            message.bytes.len > queue_bytes_max - self.queued_bytes)
            return error.SctpSendQueueFull;
        if (self.count == 0) {
            self.decay_idle(now_ms);
            self.deadline_ms = now_ms + self.options.timeout_ms;
            self.probe_at_ms = now_ms + self.rto_ms;
        }
        const start = self.queued_bytes;
        @memcpy(self.workspace.bytes[start..][0..message.bytes.len], message.bytes);
        const sequence = if (message.unordered) 0 else self.sequences[message.stream];
        if (!message.unordered) self.sequences[message.stream] +%= 1;
        const unordered: u8 = if (message.unordered) 4 else 0;
        for (self.fragments[self.count..][0..count], 0..) |*fragment, index| fragment.* = .{
            .offset = @intCast(start + index * size),
            .length = @intCast(@min(size, message.bytes.len - index * size)),
            .stream = message.stream,
            .sequence = sequence,
            .ppid = message.ppid,
            .flags = unordered | @as(u8, if (index == 0) 2 else 0) |
                @as(u8, if (index + 1 == count) 1 else 0),
        };
        self.count += @intCast(count);
        self.queued_bytes += @intCast(message.bytes.len);
        self.next_tsn +%= @intCast(count);
        std.debug.assert(self.next_tsn -% self.first_tsn == self.count);
    }

    pub fn poll(self: *Sender, now_ms: u64, output: []u8) !?packet.Input {
        try self.check_buffer(output);
        if (output.len < self.payload_bytes_max() + 12) return error.BufferTooSmall;
        try self.advance(now_ms);
        if (self.count == 0) return null;
        if (self.burst_ms != now_ms) {
            self.burst_ms = now_ms;
            self.burst_count = 0;
        }
        if (self.burst_count == 4) return null;
        if (self.timer_ms) |expiry| if (now_ms >= expiry) try self.expire(now_ms);
        const index = self.next_fragment(now_ms) orelse return null;
        const fragment = &self.fragments[index];
        if (fragment.transmissions == 32) return self.fail(error.SctpRetriesExhausted);
        const retransmit = fragment.transmissions != 0;
        const encoded = try chunks.encode_data(.{
            .tsn = self.first_tsn +% index,
            .stream = fragment.stream,
            .stream_sequence = fragment.sequence,
            .ppid = fragment.ppid,
            .flags = fragment.flags,
            .payload = self.workspace.bytes[fragment.offset..][0..fragment.length],
        }, output);
        self.commit_transmission(index, now_ms);
        if (retransmit) self.retransmitted +|= 1;
        return encoded;
    }

    pub fn acknowledge(self: *Sender, input: Acknowledgement) !AckResult {
        try self.check_buffer(input.chunk.value);
        const sack = try chunks.decode_sack(input.chunk);
        try self.advance(input.now_ms);
        const distance = sack.cumulative_tsn -% self.cumulative_tsn;
        if (distance == 0x80000000) return error.SctpAmbiguousTsn;
        if (distance > 0x80000000) return .stale;
        try self.validate_sack(sack);
        self.acknowledged +|= 1;
        const earliest = self.oldest();
        const flight = self.flight_bytes();
        const was_closed = self.receiver_window_bytes == 0;
        self.receiver_window_bytes = sack.receiver_window_bytes;
        const report = self.apply_sack(sack, input.now_ms);
        self.cumulative_tsn = sack.cumulative_tsn;
        if (self.fast_exit_tsn) |exit| {
            if (exit -% self.cumulative_tsn > 0x80000000 or exit == self.cumulative_tsn)
                self.fast_exit_tsn = null;
        }
        if (distance != 0) self.grow_cwnd(report.credited_bytes, flight);
        self.mark_missing(report, distance != 0);
        if (distance != 0 or report.highest_new != null) self.timeout_errors = 0;
        if (self.oldest() == null) {
            self.timer_ms = null;
            self.partial_bytes_acked = 0;
        } else if (self.timer_ms == null or self.was_acked(earliest)) {
            self.timer_ms = input.now_ms + self.rto_ms;
        }
        if (!was_closed and self.receiver_window_bytes == 0)
            self.probe_at_ms = input.now_ms + self.rto_ms;
        if (self.release_cumulative(input.now_ms) and self.count == 0) return .completed;
        return .applied;
    }

    pub fn available(self: *const Sender) bool {
        return self.failure == null and self.count == 0;
    }

    pub fn acknowledge_cumulative(self: *Sender, input: struct {
        cumulative_tsn: u32,
        now_ms: u64,
    }) !AckResult {
        try self.advance(input.now_ms);
        const advance_distance = input.cumulative_tsn -% self.cumulative_tsn;
        if (advance_distance == 0x80000000) return error.SctpAmbiguousTsn;
        if (advance_distance > 0x80000000) return .stale;
        if (advance_distance > self.highest_sent -% self.cumulative_tsn) return error.SctpAckUnsent;
        var gaps: [chunks.ack_blocks_max]chunks.Gap = undefined;
        var count: usize = 0;
        for (self.fragments[0..self.count], 0..) |fragment, index| {
            if (fragment.state != .gap) continue;
            const tsn = self.first_tsn +% @as(u32, @intCast(index));
            const distance = tsn -% input.cumulative_tsn;
            if (distance == 0 or distance > 0x80000000) continue;
            if (distance > std.math.maxInt(u16)) return error.SctpAckUnsent;
            const offset: u16 = @intCast(distance);
            if (count != 0 and @as(u32, gaps[count - 1].end) + 1 == @as(u32, offset)) {
                gaps[count - 1].end = offset;
            } else {
                if (count == gaps.len) return error.SctpAckBlocksFull;
                gaps[count] = .{ .start = offset, .end = offset };
                count += 1;
            }
        }
        var body: [256]u8 = undefined;
        return self.acknowledge(.{
            .chunk = try chunks.encode_sack(.{
                .cumulative_tsn = input.cumulative_tsn,
                .receiver_window_bytes = self.receiver_window_bytes,
                .gaps = gaps[0..count],
            }, &body),
            .now_ms = input.now_ms,
        });
    }

    pub fn flight_bytes(self: *const Sender) u32 {
        var total: u32 = 0;
        for (self.fragments[0..self.count]) |fragment| {
            if (fragment.state == .flight) total += congestion_bytes(fragment);
        }
        return total;
    }

    pub fn cancel(self: *Sender) void {
        self.stop(error.SctpCanceled);
    }

    pub fn reset_streams(self: *Sender, mask: u32) !void {
        if (self.failure) |failure| return failure;
        try reconfiguration.check_mask(mask, self.options.streams);
        for (self.fragments[0..self.count]) |fragment| {
            if (mask & (@as(u32, 1) << @intCast(fragment.stream)) != 0)
                return error.SctpSendQueueFull;
        }
        for (self.sequences[0..self.options.streams], 0..) |*sequence, index| {
            if (mask & (@as(u32, 1) << @intCast(index)) != 0) sequence.* = 0;
        }
    }

    fn next_fragment(self: *const Sender, now_ms: u64) ?u8 {
        const flight = self.flight_bytes();
        for (self.fragments[0..self.count], 0..) |fragment, index| {
            if (fragment.state != .retry) continue;
            if (!self.fast_permit and flight + congestion_bytes(fragment) > self.cwnd_bytes)
                return null;
            return @intCast(index);
        }
        for (self.fragments[0..self.count], 0..) |fragment, index| {
            if (fragment.state != .unsent) continue;
            if (flight >= self.cwnd_bytes) return null;
            const credit = self.receiver_window_bytes -|
                self.outstanding_payload_bytes();
            if (fragment.length > credit) {
                if (self.receiver_window_bytes != 0 or self.oldest() != null or
                    now_ms < self.probe_at_ms) return null;
            }
            return @intCast(index);
        }
        return null;
    }

    fn commit_transmission(self: *Sender, index: u8, now_ms: u64) void {
        const fragment = &self.fragments[index];
        const tsn = self.first_tsn +% index;
        const retransmit = fragment.transmissions != 0;
        const earliest = self.oldest();
        if (retransmit) {
            self.sample_tsn = null;
        } else {
            self.highest_sent = tsn;
            if (self.sample_tsn == null) {
                self.sample_tsn = tsn;
                self.sample_sent_ms = now_ms;
            }
        }
        if (!retransmit) fragment.probe = self.receiver_window_bytes == 0;
        fragment.state = .flight;
        fragment.transmissions += 1;
        fragment.sent_ms = now_ms;
        fragment.ack_serial = self.acknowledged;
        if (self.timer_ms == null or (retransmit and earliest == index))
            self.timer_ms = now_ms + self.rto_ms;
        self.sent +|= 1;
        self.burst_count += 1;
        self.fast_permit = false;
        self.last_sent_ms = now_ms;
    }

    fn validate_sack(self: *const Sender, sack: chunks.Sack) !void {
        const sent_distance = self.highest_sent -% self.cumulative_tsn;
        const cumulative_distance = sack.cumulative_tsn -% self.cumulative_tsn;
        if (cumulative_distance > sent_distance) return error.SctpAckUnsent;
        for (0..sack.gaps_bytes.len / 4) |index| {
            const gap = try sack.gap(index);
            if (cumulative_distance + @as(u64, gap.end) > sent_distance)
                return error.SctpAckUnsent;
        }
    }

    const Report = struct {
        credited_bytes: u32 = 0,
        highest_new: ?u32 = null,
        reneged: u64 = 0,
    };

    fn apply_sack(self: *Sender, sack: chunks.Sack, now_ms: u64) Report {
        var report: Report = .{};
        for (self.fragments[0..self.count], 0..) |*fragment, index| {
            if (fragment.state == .unsent or fragment.state == .cumulative) continue;
            const tsn = self.first_tsn +% @as(u32, @intCast(index));
            const distance = tsn -% sack.cumulative_tsn;
            const cumulative = distance == 0 or distance > 0x80000000;
            if (cumulative or gap_contains(sack, distance)) {
                if (!fragment.credited) {
                    fragment.credited = true;
                    if (!fragment.probe) report.credited_bytes += congestion_bytes(fragment.*);
                    report.highest_new = tsn;
                }
                fragment.state = if (cumulative) .cumulative else .gap;
                fragment.misses = 0;
                if (self.sample_tsn == tsn) {
                    self.sample_rtt(now_ms - self.sample_sent_ms);
                    self.sample_tsn = null;
                }
            } else if (fragment.state == .gap) {
                fragment.state = .flight;
                report.reneged |= @as(u64, 1) << @as(u6, @intCast(index));
            }
        }
        return report;
    }

    fn mark_missing(self: *Sender, report: Report, advanced: bool) void {
        var loss = false;
        for (self.fragments[0..self.count], 0..) |*fragment, index| {
            if (fragment.state != .flight or fragment.fast_done) continue;
            const tsn = self.first_tsn +% @as(u32, @intCast(index));
            const below_new = if (report.highest_new) |high|
                high -% tsn < 0x80000000 and high != tsn
            else
                false;
            const reneged = report.reneged & (@as(u64, 1) << @as(u6, @intCast(index))) != 0;
            if (below_new or reneged or (self.fast_exit_tsn != null and advanced))
                fragment.misses = @min(fragment.misses + 1, 3);
            if (fragment.misses < 3) continue;
            fragment.state = .retry;
            fragment.fast_done = true;
            loss = true;
        }
        if (loss and self.fast_exit_tsn == null) {
            self.ssthresh_bytes = @max(self.cwnd_bytes / 2, 4 * self.chunk_bytes_max());
            self.cwnd_bytes = self.ssthresh_bytes;
            self.partial_bytes_acked = 0;
            self.fast_exit_tsn = self.highest_sent;
            self.fast_permit = true;
        }
    }

    fn expire(self: *Sender, now_ms: u64) !void {
        const index = self.oldest() orelse {
            self.timer_ms = null;
            return;
        };
        const fragment = self.fragments[index];
        const live_probe = fragment.probe and self.receiver_window_bytes == 0 and
            self.acknowledged > fragment.ack_serial;
        if (!live_probe) {
            if (self.timeout_errors == 10) return self.fail(error.SctpRetriesExhausted);
            self.timeout_errors += 1;
            self.ssthresh_bytes = @max(self.cwnd_bytes / 2, 4 * self.chunk_bytes_max());
            self.cwnd_bytes = self.chunk_bytes_max();
            self.partial_bytes_acked = 0;
        }
        self.rto_ms = @min(self.rto_ms * 2, 60000);
        self.timer_ms = null;
        self.probe_at_ms = now_ms + self.rto_ms;
        self.fast_exit_tsn = null;
        self.fast_permit = false;
        self.sample_tsn = null;
        for (self.fragments[0..self.count]) |*value| {
            if (value.state == .flight) value.state = .retry;
        }
    }

    fn grow_cwnd(self: *Sender, newly_acked: u32, flight_before: u32) void {
        if (newly_acked == 0) return;
        if (self.fast_exit_tsn != null or flight_before < self.cwnd_bytes) return;
        if (self.cwnd_bytes <= self.ssthresh_bytes) {
            self.cwnd_bytes += @min(newly_acked, self.chunk_bytes_max());
        } else {
            self.partial_bytes_acked += newly_acked;
            if (self.partial_bytes_acked >= self.cwnd_bytes) {
                self.partial_bytes_acked -= self.cwnd_bytes;
                self.cwnd_bytes += self.chunk_bytes_max();
            }
        }
        self.cwnd_bytes = @min(self.cwnd_bytes, 1048576);
    }

    fn sample_rtt(self: *Sender, elapsed_ms: u64) void {
        const sample: u32 = @intCast(@min(elapsed_ms, 60000));
        if (self.srtt_ms) |previous| {
            const difference = if (previous > sample) previous - sample else sample - previous;
            self.rttvar_ms = @max(1, (3 * self.rttvar_ms + difference) / 4);
            self.srtt_ms = (7 * previous + sample) / 8;
        } else {
            self.srtt_ms = sample;
            self.rttvar_ms = @max(1, sample / 2);
        }
        self.rto_ms = std.math.clamp(self.srtt_ms.? + 4 * self.rttvar_ms, 1000, 60000);
    }

    fn decay_idle(self: *Sender, now_ms: u64) void {
        const periods = @min((now_ms - self.last_sent_ms) / self.rto_ms, 16);
        if (periods == 0) return;
        self.ssthresh_bytes = self.cwnd_bytes;
        for (0..@intCast(periods)) |_| {
            self.cwnd_bytes = @max(self.cwnd_bytes / 2, 4 * self.chunk_bytes_max());
        }
        self.last_sent_ms = now_ms;
    }

    fn outstanding_payload_bytes(self: *const Sender) u32 {
        var total: u32 = 0;
        for (self.fragments[0..self.count]) |fragment| {
            if (fragment.state == .flight) total += fragment.length;
        }
        return total;
    }

    fn oldest(self: *const Sender) ?u8 {
        for (self.fragments[0..self.count], 0..) |fragment, index| {
            if (fragment.state == .flight or fragment.state == .retry) return @intCast(index);
        }
        return null;
    }

    fn was_acked(self: *const Sender, index: ?u8) bool {
        const value = index orelse return false;
        return self.fragments[value].state == .gap or self.fragments[value].state == .cumulative;
    }

    fn release_cumulative(self: *Sender, now_ms: u64) bool {
        var released: u8 = 0;
        var messages: u32 = 0;
        for (self.fragments[0..self.count]) |fragment| {
            if (fragment.state != .cumulative) break;
            released += 1;
            if (fragment.flags & 1 != 0) messages += 1;
        }
        if (released == 0) return false;
        const remaining = self.count - released;
        const kept_offset = if (remaining == 0)
            self.queued_bytes
        else
            self.fragments[released].offset;
        const kept_bytes = self.queued_bytes - kept_offset;
        std.mem.copyForwards(
            u8,
            self.workspace.bytes[0..kept_bytes],
            self.workspace.bytes[kept_offset..self.queued_bytes],
        );
        std.crypto.secureZero(u8, self.workspace.bytes[kept_bytes..self.queued_bytes]);
        std.mem.copyForwards(
            Fragment,
            self.fragments[0..remaining],
            self.fragments[released..self.count],
        );
        @memset(self.fragments[remaining..self.count], .{});
        for (self.fragments[0..remaining]) |*fragment| fragment.offset -= kept_offset;
        self.count = remaining;
        self.queued_bytes = kept_bytes;
        self.first_tsn +%= released;
        std.debug.assert(self.next_tsn -% self.first_tsn == self.count);
        if (messages != 0) self.deadline_ms = now_ms + self.options.timeout_ms;
        if (remaining == 0) {
            self.timer_ms = null;
            self.sample_tsn = null;
        }
        return messages != 0;
    }

    fn payload_bytes_max(self: *const Sender) u16 {
        return self.options.mtu_bytes - packet.header_bytes - 16;
    }

    fn chunk_bytes_max(self: *const Sender) u32 {
        return self.options.mtu_bytes - packet.header_bytes;
    }

    fn advance(self: *Sender, now_ms: u64) !void {
        if (self.failure) |failure| return failure;
        if (now_ms < self.last_ms) return error.SctpClockWentBackwards;
        if (now_ms > std.math.maxInt(u64) - 3600000) return error.SctpClockOverflow;
        self.last_ms = now_ms;
        if (self.count != 0 and now_ms >= self.deadline_ms)
            return self.fail(error.SctpSendDeadline);
    }

    fn check_buffer(self: *const Sender, bytes: []const u8) !void {
        if (packet.overlap(bytes, std.mem.asBytes(self)) or
            packet.overlap(bytes, std.mem.asBytes(self.workspace))) return error.SctpAliasedBuffer;
    }

    fn clear_message(self: *Sender) void {
        std.crypto.secureZero(u8, &self.workspace.bytes);
        self.fragments = @splat(.{});
        self.count = 0;
        self.queued_bytes = 0;
        self.timer_ms = null;
        self.sample_tsn = null;
    }

    fn fail(self: *Sender, failure: anyerror) anyerror {
        self.stop(failure);
        return self.failure.?;
    }

    fn stop(self: *Sender, failure: anyerror) void {
        if (self.failure == null) {
            self.failure = failure;
            self.clear_message();
        }
    }
};

fn initial_cwnd(options: Options) u32 {
    const pmdcs: u32 = options.mtu_bytes - packet.header_bytes;
    return @min(4 * pmdcs, @max(2 * pmdcs, @as(u32, if (options.ipv6) 4344 else 4404)));
}

fn congestion_bytes(fragment: Fragment) u32 {
    return (@as(u32, fragment.length) + 19) & ~@as(u32, 3);
}

fn gap_contains(sack: chunks.Sack, distance: u32) bool {
    for (0..sack.gaps_bytes.len / 4) |index| {
        const offset = index * 4;
        const start = std.mem.readInt(u16, sack.gaps_bytes[offset..][0..2], .big);
        const end = std.mem.readInt(u16, sack.gaps_bytes[offset + 2 ..][0..2], .big);
        if (distance >= start and distance <= end) return true;
    }
    return false;
}

const Fixture = struct {
    workspace: *Workspace,
    sender: Sender,
    output: [mtu_bytes_max]u8 = undefined,

    fn init(options: Options) !Fixture {
        const workspace = try std.testing.allocator.create(Workspace);
        errdefer std.testing.allocator.destroy(workspace);
        return .{ .workspace = workspace, .sender = try Sender.init(workspace, options) };
    }

    fn deinit(self: *Fixture) void {
        self.sender.cancel();
        std.testing.allocator.destroy(self.workspace);
    }

    fn enqueue(self: *Fixture, bytes: []const u8) !void {
        try self.sender.enqueue(.{ .bytes = bytes, .stream = 0, .ppid = 53 }, 0);
    }

    fn poll(self: *Fixture, now_ms: u64) !?chunks.Data {
        const value = try self.sender.poll(now_ms, &self.output) orelse return null;
        return try chunks.decode_data(value);
    }

    fn ack(self: *Fixture, sack: chunks.SackEncoding, now_ms: u64) !AckResult {
        var output: [512]u8 = undefined;
        return self.sender.acknowledge(.{
            .chunk = try chunks.encode_sack(sack, &output),
            .now_ms = now_ms,
        });
    }
};

const test_options: Options = .{
    .initial_tsn = 100,
    .streams = 2,
    .receiver_window_bytes = 65536,
    .now_ms = 0,
};

test "SCTP send: fragments preserve bytes flags TSN wrap and ordered SSN admission" {
    var options = test_options;
    options.initial_tsn = 0xffffffff;
    var fixture = try Fixture.init(options);
    defer fixture.deinit();
    const payload: [1500]u8 = @splat('z');
    try fixture.enqueue(&payload);
    const largest: [message_bytes_max]u8 = @splat('l');
    try std.testing.expectError(error.SctpSendQueueFull, fixture.enqueue(&largest));
    const first = (try fixture.poll(0)).?;
    try std.testing.expectEqual(@as(u32, 0xffffffff), first.tsn);
    try std.testing.expectEqual(@as(u8, 2), first.flags);
    try std.testing.expectEqual(@as(usize, 1132), first.payload.len);
    try std.testing.expect(std.mem.allEqual(u8, first.payload, 'z'));
    const last = (try fixture.poll(0)).?;
    try std.testing.expectEqual(@as(u32, 0), last.tsn);
    try std.testing.expectEqual(@as(u8, 1), last.flags);
    try std.testing.expectEqual(@as(usize, 368), last.payload.len);
    try std.testing.expectEqual(AckResult.completed, try fixture.ack(.{
        .cumulative_tsn = 0,
        .receiver_window_bytes = 65536,
    }, 100));
    try std.testing.expect(std.mem.allEqual(u8, &fixture.workspace.bytes, 0));
    try fixture.sender.enqueue(.{ .bytes = "next", .stream = 0, .ppid = 53 }, 100);
    const next = (try fixture.poll(100)).?;
    try std.testing.expectEqual(@as(u16, 1), next.stream_sequence);
    try std.testing.expectEqual(@as(u8, 3), next.flags);
}

test "SCTP send: SSN reset waits for retained data and preserves TSN and other streams" {
    var fixture = try Fixture.init(test_options);
    defer fixture.deinit();
    fixture.sender.sequences[1] = 9;
    try fixture.enqueue("before");
    try std.testing.expectError(error.SctpSendQueueFull, fixture.sender.reset_streams(1));
    _ = (try fixture.poll(0)).?;
    _ = try fixture.ack(.{ .cumulative_tsn = 100, .receiver_window_bytes = 65536 }, 10);
    const next_tsn = fixture.sender.next_tsn;
    try fixture.sender.reset_streams(1);
    try std.testing.expectEqual(@as(u16, 0), fixture.sender.sequences[0]);
    try std.testing.expectEqual(@as(u16, 9), fixture.sender.sequences[1]);
    try fixture.sender.enqueue(.{ .bytes = "after", .stream = 0, .ppid = 53 }, 10);
    const next = (try fixture.poll(10)).?;
    try std.testing.expectEqual(@as(u16, 0), next.stream_sequence);
    try std.testing.expectEqual(next_tsn, next.tsn);
}

test "SCTP send: SHUTDOWN acknowledgement preserves gaps and window" {
    var fixture = try Fixture.init(test_options);
    defer fixture.deinit();
    const payload: [4500]u8 = @splat('s');
    try fixture.enqueue(&payload);
    for (0..4) |_| _ = (try fixture.poll(0)).?;
    _ = try fixture.ack(.{
        .cumulative_tsn = 99,
        .receiver_window_bytes = 50000,
        .gaps = &.{.{ .start = 2, .end = 4 }},
    }, 10);
    _ = try fixture.sender.acknowledge_cumulative(.{ .cumulative_tsn = 100, .now_ms = 20 });
    try std.testing.expectEqual(@as(u32, 50000), fixture.sender.receiver_window_bytes);
    try std.testing.expectEqual(State.gap, fixture.sender.fragments[1].state);
    try std.testing.expectEqual(@as(u8, 0), fixture.sender.fragments[1].misses);
    try std.testing.expect(!fixture.sender.available());
    try std.testing.expectError(error.SctpAckUnsent, fixture.sender.acknowledge_cumulative(.{
        .cumulative_tsn = 104,
        .now_ms = 20,
    }));
    try std.testing.expectEqual(AckResult.completed, try fixture.sender.acknowledge_cumulative(.{
        .cumulative_tsn = 103,
        .now_ms = 30,
    }));
}

test "SCTP send: identical SACKs do not invent fast loss or grow congestion credit" {
    var fixture = try Fixture.init(test_options);
    defer fixture.deinit();
    const payload: [10000]u8 = @splat('x');
    try fixture.enqueue(&payload);
    for (0..4) |_| _ = (try fixture.poll(0)).?;
    try std.testing.expect((try fixture.poll(0)) == null);
    const cwnd = fixture.sender.cwnd_bytes;
    for (0..5) |_| _ = try fixture.ack(.{
        .cumulative_tsn = 99,
        .receiver_window_bytes = 65536,
        .gaps = &.{.{ .start = 2, .end = 2 }},
    }, 10);
    try std.testing.expectEqual(@as(u8, 1), fixture.sender.fragments[0].misses);
    try std.testing.expectEqual(cwnd, fixture.sender.cwnd_bytes);
    for (3..5) |end| _ = try fixture.ack(.{
        .cumulative_tsn = 99,
        .receiver_window_bytes = 65536,
        .gaps = &.{.{ .start = 2, .end = @intCast(end) }},
    }, 20);
    const retransmitted = (try fixture.poll(20)).?;
    try std.testing.expectEqual(@as(u32, 100), retransmitted.tsn);
    try std.testing.expectEqual(@as(u32, 1), fixture.sender.retransmitted);
    try std.testing.expect(fixture.sender.fast_exit_tsn != null);
    try std.testing.expect(fixture.sender.sample_tsn == null);
    try std.testing.expectEqual(State.gap, fixture.sender.fragments[1].state);
    try std.testing.expectEqualSlices(u8, payload[0..1132], retransmitted.payload);
}

test "SCTP send: gap acknowledgements retain data and reneging counts one miss per SACK" {
    var fixture = try Fixture.init(test_options);
    defer fixture.deinit();
    const payload: [4500]u8 = @splat('r');
    try fixture.enqueue(&payload);
    for (0..4) |_| _ = (try fixture.poll(0)).?;
    _ = try fixture.ack(.{
        .cumulative_tsn = 99,
        .receiver_window_bytes = 65536,
        .gaps = &.{.{ .start = 2, .end = 4 }},
    }, 10);
    try std.testing.expect(!fixture.sender.available());
    try std.testing.expectEqualSlices(u8, &payload, fixture.workspace.bytes[0..payload.len]);
    _ = try fixture.ack(.{ .cumulative_tsn = 99, .receiver_window_bytes = 65536 }, 20);
    try std.testing.expectEqual(State.flight, fixture.sender.fragments[1].state);
    try std.testing.expectEqual(@as(u8, 1), fixture.sender.fragments[1].misses);
    const repeated = (try fixture.poll(1000)).?;
    try std.testing.expectEqual(@as(u32, 100), repeated.tsn);
    try std.testing.expectEqual(@as(u32, 1148), fixture.sender.cwnd_bytes);
    try std.testing.expectEqual(@as(u32, 2000), fixture.sender.rto_ms);
    try std.testing.expect(fixture.sender.srtt_ms == null);
}

test "SCTP send: timer only restarts when earliest outstanding data is acknowledged" {
    var fixture = try Fixture.init(test_options);
    defer fixture.deinit();
    const payload: [4500]u8 = @splat('t');
    try fixture.enqueue(&payload);
    for (0..4) |_| _ = (try fixture.poll(0)).?;
    _ = try fixture.ack(.{
        .cumulative_tsn = 99,
        .receiver_window_bytes = 65536,
        .gaps = &.{.{ .start = 4, .end = 4 }},
    }, 10);
    try std.testing.expectEqual(@as(?u64, 1000), fixture.sender.timer_ms);
    _ = try fixture.ack(.{ .cumulative_tsn = 100, .receiver_window_bytes = 65536 }, 100);
    try std.testing.expectEqual(@as(?u64, 1100), fixture.sender.timer_ms);
    try std.testing.expectEqual(@as(?u32, 100), fixture.sender.srtt_ms);
    try std.testing.expectEqual(@as(u32, 1000), fixture.sender.rto_ms);
    try std.testing.expectEqual(AckResult.completed, try fixture.ack(.{
        .cumulative_tsn = 103,
        .receiver_window_bytes = 65536,
    }, 120));
    try std.testing.expect(fixture.sender.timer_ms == null);
}

test "SCTP send: zero window probes wait back off and preserve live receiver credit" {
    var options = test_options;
    options.receiver_window_bytes = 0;
    var fixture = try Fixture.init(options);
    defer fixture.deinit();
    try fixture.enqueue("probe");
    try std.testing.expect((try fixture.poll(999)) == null);
    try std.testing.expectEqualStrings("probe", (try fixture.poll(1000)).?.payload);
    const cwnd = fixture.sender.cwnd_bytes;
    _ = try fixture.ack(.{ .cumulative_tsn = 99, .receiver_window_bytes = 0 }, 1001);
    try std.testing.expectEqualStrings("probe", (try fixture.poll(2000)).?.payload);
    try std.testing.expectEqual(@as(u8, 0), fixture.sender.timeout_errors);
    try std.testing.expectEqual(cwnd, fixture.sender.cwnd_bytes);
    try std.testing.expectEqual(@as(u32, 2000), fixture.sender.rto_ms);
    try std.testing.expectEqual(AckResult.completed, try fixture.ack(.{
        .cumulative_tsn = 100,
        .receiver_window_bytes = 0,
    }, 2001));
    try fixture.sender.enqueue(.{ .bytes = "after", .stream = 0, .ppid = 53 }, 2001);
    try std.testing.expect((try fixture.poll(4000)) == null);
    try std.testing.expectEqualStrings("after", (try fixture.poll(4001)).?.payload);
}

test "SCTP send: hostile SACKs cannot acknowledge unsent data or change receiver credit" {
    var fixture = try Fixture.init(test_options);
    defer fixture.deinit();
    try fixture.enqueue("data");
    try std.testing.expectError(error.SctpAckUnsent, fixture.ack(.{
        .cumulative_tsn = 100,
        .receiver_window_bytes = 0,
    }, 0));
    _ = (try fixture.poll(0)).?;
    try std.testing.expectError(error.SctpAckUnsent, fixture.ack(.{
        .cumulative_tsn = 99,
        .receiver_window_bytes = 0,
        .gaps = &.{.{ .start = 2, .end = 2 }},
    }, 1));
    try std.testing.expectEqual(@as(u32, 65536), fixture.sender.receiver_window_bytes);
    try std.testing.expectEqual(AckResult.stale, try fixture.ack(.{
        .cumulative_tsn = 98,
        .receiver_window_bytes = 0,
    }, 2));
    try std.testing.expectEqual(@as(u32, 0), fixture.sender.acknowledged);
    try std.testing.expectError(error.SctpAmbiguousTsn, fixture.ack(.{
        .cumulative_tsn = 99 + 0x80000000,
        .receiver_window_bytes = 0,
    }, 3));
}

test "SCTP send: buffer exhaustion aliases cancellation and deadlines preserve explicit errors" {
    var fixture = try Fixture.init(test_options);
    defer fixture.deinit();
    try std.testing.expectError(error.SctpAliasedBuffer, fixture.enqueue(
        fixture.workspace.bytes[0..1],
    ));
    try fixture.enqueue("secret");
    try std.testing.expectError(error.BufferTooSmall, fixture.sender.poll(0, &.{}));
    try std.testing.expectEqual(@as(u32, 0), fixture.sender.sent);
    try std.testing.expectError(error.SctpAliasedBuffer, fixture.sender.poll(
        0,
        fixture.workspace.bytes[0..1200],
    ));
    try std.testing.expectError(error.SctpSendDeadline, fixture.poll(120000));
    try std.testing.expect(std.mem.allEqual(u8, &fixture.workspace.bytes, 0));
    fixture.sender.cancel();
    try std.testing.expectError(error.SctpSendDeadline, fixture.poll(120001));
}

test "SCTP send: maximum message survives loss duplicated delivery and TSN wrap" {
    const receive = @import("receive.zig");
    const workspace = try std.testing.allocator.create(receive.Workspace);
    defer std.testing.allocator.destroy(workspace);
    var options = test_options;
    options.initial_tsn = 0xfffffffe;
    var receiver = try receive.Receiver.init(workspace, .{
        .initial_tsn = options.initial_tsn,
        .streams = 2,
    });
    defer receiver.cancel();
    var fixture = try Fixture.init(options);
    defer fixture.deinit();
    var payload: [65536]u8 = undefined;
    for (&payload, 0..) |*byte, index| byte.* = @truncate(index * 73 + 19);
    try fixture.enqueue(&payload);
    var dropped = false;
    var delivered = false;
    var ack_buffer: [512]u8 = undefined;
    for (0..2000) |step| {
        const now_ms = step * 10;
        for (0..4) |_| {
            const data = try fixture.poll(now_ms) orelse break;
            if (!dropped) {
                dropped = true;
                continue;
            }
            _ = try receiver.receive(data);
            if (data.tsn & 1 == 0) _ = try receiver.receive(data);
            if (try receiver.next_message()) |loan| {
                try std.testing.expect(!delivered);
                try std.testing.expectEqualSlices(u8, &payload, loan.bytes);
                delivered = true;
                try receiver.release(loan.token);
            }
            if (try receiver.sack(&ack_buffer)) |sack| _ = try fixture.sender.acknowledge(.{
                .chunk = sack,
                .now_ms = now_ms,
            });
        }
        if (fixture.sender.available()) break;
    }
    try std.testing.expect(delivered);
    try std.testing.expect(fixture.sender.available());
    try std.testing.expect(fixture.sender.retransmitted > 0);
    try std.testing.expect(std.mem.allEqual(u8, &fixture.workspace.bytes, 0));
}

test "SCTP send: unordered messages preserve SSN and idle decay bounds a grown window" {
    var options = test_options;
    options.ipv6 = true;
    var fixture = try Fixture.init(options);
    defer fixture.deinit();
    try std.testing.expectEqual(@as(u32, 4344), fixture.sender.cwnd_bytes);
    fixture.sender.sequences[1] = 65535;
    try fixture.sender.enqueue(.{
        .bytes = "unordered",
        .stream = 1,
        .ppid = 51,
        .unordered = true,
    }, 0);
    const data = (try fixture.poll(0)).?;
    try std.testing.expectEqual(@as(u8, 7), data.flags);
    try std.testing.expectEqual(@as(u16, 0), data.stream_sequence);
    try std.testing.expectEqual(@as(u16, 65535), fixture.sender.sequences[1]);
    _ = try fixture.ack(.{ .cumulative_tsn = 100, .receiver_window_bytes = 65536 }, 10);
    fixture.sender.cwnd_bytes = 65536;
    try fixture.sender.enqueue(.{ .bytes = "ordered", .stream = 1, .ppid = 53 }, 6000);
    try std.testing.expectEqual(@as(u32, 4592), fixture.sender.cwnd_bytes);
    try std.testing.expectEqual(@as(u16, 0), fixture.sender.sequences[1]);
    try std.testing.expectEqual(@as(u16, 65535), (try fixture.poll(6000)).?.stream_sequence);
}

test "SCTP send: saturated statistics continue and repeated silent loss erases queued bytes" {
    var options = test_options;
    options.timeout_ms = 3600000;
    var fixture = try Fixture.init(options);
    defer fixture.deinit();
    try fixture.enqueue("erase");
    _ = (try fixture.poll(0)).?;
    for (0..10) |_| {
        const expiry = fixture.sender.timer_ms.?;
        _ = (try fixture.poll(expiry)).?;
    }
    try std.testing.expectError(error.SctpRetriesExhausted, fixture.poll(
        fixture.sender.timer_ms.?,
    ));
    try std.testing.expect(std.mem.allEqual(u8, &fixture.workspace.bytes, 0));
    fixture.sender = try Sender.init(fixture.workspace, options);
    try fixture.enqueue("continues");
    fixture.sender.sent = std.math.maxInt(u32);
    fixture.sender.acknowledged = std.math.maxInt(u32);
    try std.testing.expectEqualStrings("continues", (try fixture.poll(0)).?.payload);
    try std.testing.expectEqual(AckResult.completed, try fixture.ack(.{
        .cumulative_tsn = 100,
        .receiver_window_bytes = 65536,
    }, 10));
    try std.testing.expectEqual(std.math.maxInt(u32), fixture.sender.sent);
    try std.testing.expectEqual(std.math.maxInt(u32), fixture.sender.acknowledged);
}

test "SCTP send: queued messages pipeline in TSN order and release acknowledged bytes" {
    var fixture = try Fixture.init(test_options);
    defer fixture.deinit();
    const first: [2000]u8 = @splat('a');
    const second: [1500]u8 = @splat('b');
    try fixture.enqueue(&first);
    try fixture.enqueue(&second);
    try fixture.sender.enqueue(.{ .bytes = "third", .stream = 1, .ppid = 51 }, 0);
    try std.testing.expectEqual(@as(u8, 5), fixture.sender.count);
    var sent: [5]chunks.Data = undefined;
    for (&sent, 0..) |*data, index| {
        data.* = (try fixture.poll(index / 4)).?;
        try std.testing.expectEqual(@as(u32, @intCast(100 + index)), data.tsn);
    }
    const flags = [_]u8{ 2, 1, 2, 1, 3 };
    const sequences = [_]u16{ 0, 0, 1, 1, 0 };
    for (sent, flags, sequences) |data, flag, sequence| {
        try std.testing.expectEqual(flag, data.flags);
        try std.testing.expectEqual(sequence, data.stream_sequence);
    }
    try std.testing.expectEqual(@as(u32, 51), sent[4].ppid);
    try std.testing.expectEqual(AckResult.applied, try fixture.ack(.{
        .cumulative_tsn = 101,
        .receiver_window_bytes = 65536,
    }, 10));
    try std.testing.expectEqual(@as(u8, 3), fixture.sender.count);
    try std.testing.expectEqual(@as(u32, 102), fixture.sender.first_tsn);
    try std.testing.expectEqualSlices(u8, &second, fixture.workspace.bytes[0..second.len]);
    try std.testing.expectEqualStrings("third", fixture.workspace.bytes[second.len..][0..5]);
    const tail = fixture.workspace.bytes[second.len + 5 ..];
    try std.testing.expect(std.mem.allEqual(u8, tail, 0));
    try fixture.sender.enqueue(.{ .bytes = &first, .stream = 0, .ppid = 53 }, 10);
    try std.testing.expectEqual(@as(u32, 105), (try fixture.poll(10)).?.tsn);
    try std.testing.expectEqual(@as(u32, 106), (try fixture.poll(10)).?.tsn);
    try std.testing.expectEqual(AckResult.completed, try fixture.ack(.{
        .cumulative_tsn = 106,
        .receiver_window_bytes = 65536,
    }, 20));
    try std.testing.expect(fixture.sender.available());
    try std.testing.expect(std.mem.allEqual(u8, &fixture.workspace.bytes, 0));
}

test "SCTP send: hostile SACK windows clocks and retries stay bounded fuzz" {
    try std.testing.fuzz({}, fuzz_sender, .{});
}

test "SCTP send: a successful zero window probe never grows a reduced congestion window" {
    var options = test_options;
    options.receiver_window_bytes = 0;
    var fixture = try Fixture.init(options);
    defer fixture.deinit();
    fixture.sender.cwnd_bytes = fixture.sender.chunk_bytes_max();
    const before = fixture.sender.cwnd_bytes;
    const payload: [1132]u8 = @splat('p');
    try fixture.enqueue(&payload);
    _ = (try fixture.poll(1000)).?;
    _ = try fixture.ack(.{ .cumulative_tsn = 100, .receiver_window_bytes = 0 }, 1010);
    try std.testing.expectEqual(before, fixture.sender.cwnd_bytes);
}

fn fuzz_sender(_: void, smith: *std.testing.Smith) !void {
    var options = test_options;
    options.initial_tsn = smith.value(u32);
    options.receiver_window_bytes = smith.value(u32);
    var fixture = try Fixture.init(options);
    defer fixture.deinit();
    var payload: [4096]u8 = undefined;
    var now: u64 = 0;
    for (0..96) |_| {
        now += smith.index(2001);
        if (fixture.sender.available()) {
            const length = 1 + smith.index(payload.len);
            @memset(payload[0..length], smith.value(u8));
            try fixture.sender.enqueue(.{
                .bytes = payload[0..length],
                .stream = @intCast(smith.index(2)),
                .ppid = 53,
                .unordered = smith.value(bool),
            }, now);
        }
        if (smith.value(bool)) {
            const length = smith.index(fixture.output.len + 1);
            _ = fixture.sender.poll(now, fixture.output[0..length]) catch {};
        } else {
            const sent = fixture.sender.highest_sent -% fixture.sender.cumulative_tsn;
            const sequential = smith.value(bool);
            const step: u32 = if (sequential) @intCast(smith.index(sent + 2)) else smith.value(u32);
            const gap_start: u16 = @intCast(1 + smith.index(65));
            const gap: [1]chunks.Gap = .{.{ .start = gap_start, .end = gap_start }};
            _ = fixture.ack(.{
                .cumulative_tsn = fixture.sender.cumulative_tsn +% step,
                .receiver_window_bytes = if (smith.value(bool)) 0 else smith.value(u32),
                .gaps = if (smith.value(bool)) &gap else &.{},
            }, now) catch {};
        }
        try check_sender(&fixture.sender);
        if (fixture.sender.failure != null) break;
    }
}

fn check_sender(sender: *const Sender) !void {
    try std.testing.expect(sender.count <= chunks_max);
    try std.testing.expect(sender.cwnd_bytes >= sender.chunk_bytes_max());
    try std.testing.expect(sender.cwnd_bytes <= 1048576);
    try std.testing.expect(sender.rto_ms >= 1000 and sender.rto_ms <= 60000);
    try std.testing.expect(sender.flight_bytes() <= chunks_max * mtu_bytes_max);
    try std.testing.expect(sender.queued_bytes <= queue_bytes_max);
    try std.testing.expectEqual(@as(u32, sender.count), sender.next_tsn -% sender.first_tsn);
    for (sender.fragments[0..sender.count]) |fragment| {
        try std.testing.expect(fragment.length <= sender.payload_bytes_max());
        try std.testing.expect(fragment.offset + fragment.length <= message_bytes_max);
        try std.testing.expect(fragment.transmissions <= 32);
        if (fragment.state == .unsent) {
            try std.testing.expectEqual(@as(u8, 0), fragment.transmissions);
        } else try std.testing.expect(fragment.transmissions != 0);
    }
    if (sender.failure != null) {
        try std.testing.expectEqual(@as(u8, 0), sender.count);
        try std.testing.expect(std.mem.allEqual(u8, &sender.workspace.bytes, 0));
    }
}
