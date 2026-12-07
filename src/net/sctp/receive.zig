const std = @import("std");
const packet = @import("packet.zig");
const chunks = @import("chunks.zig");
const reconfiguration = @import("reconfiguration.zig");

pub const slots_max = 64;
pub const messages_max = 4;
pub const streams_max = 32;
pub const fragment_bytes_max = 2048;
pub const message_bytes_max = 65536;
pub const window_bytes = message_bytes_max;
pub const storage_bytes_max = slots_max * fragment_bytes_max + messages_max * message_bytes_max;
pub const Workspace = struct {
    fragments: [slots_max][fragment_bytes_max]u8,
    messages: [messages_max][message_bytes_max]u8,
};

pub const Options = struct { initial_tsn: u32, streams: u16, generation: u32 = 1 };
pub const Admission = enum { accepted, duplicate, outside_window, window_full, invalid_stream };
pub const Borrow = struct {
    bytes: []const u8,
    token: u64,
    ppid: u32,
    stream: u16,
    stream_sequence: u16,
    unordered: bool,
};
const Slot = struct {
    tsn: u32 = 0,
    ppid: u32 = 0,
    stream: u16 = 0,
    sequence: u16 = 0,
    length: u16 = 0,
    flags: u8 = 0,
    used: bool = false,
};
const MessageState = enum { free, building, ready, borrowed };
const Message = struct {
    state: MessageState = .free,
    first_tsn: u32 = 0,
    next_tsn: u32 = 0,
    ppid: u32 = 0,
    length: u32 = 0,
    stream: u16 = 0,
    sequence: u16 = 0,
    unordered: bool = false,
};

pub const Receiver = struct {
    workspace: *Workspace,
    options: Options,
    cumulative_tsn: u32,
    seen: u64 = 0,
    buffered_bytes: u32 = 0,
    received_chunks: u32 = 0,
    slots: [slots_max]Slot = @splat(.{}),
    messages: [messages_max]Message = @splat(.{}),
    expected_sequences: [streams_max]u16 = @splat(0),
    duplicates: [chunks.ack_blocks_max]u32 = undefined,
    duplicates_count: u8 = 0,
    sack_pending: bool = false,
    advertised_bytes: u32 = window_bytes,
    borrowed: ?u8 = null,
    borrow_sequence: u32 = 0,
    failure: ?anyerror = null,
    reset_mask: u32 = 0,
    reset_tsn: u32 = 0,

    pub fn init(workspace: *Workspace, options: Options) !Receiver {
        if (options.streams == 0 or options.streams > streams_max)
            return error.SctpInvalidStreamCount;
        if (options.generation == 0) return error.SctpInvalidGeneration;
        @memset(std.mem.asBytes(workspace), 0);
        return .{
            .workspace = workspace,
            .options = options,
            .cumulative_tsn = options.initial_tsn -% 1,
        };
    }

    pub fn receive(self: *Receiver, data: chunks.Data) !Admission {
        try self.check_open();
        try self.check_buffer(data.payload);
        self.received_chunks +|= 1;
        if (data.payload.len == 0) return self.fail(error.SctpEmptyData);
        if (data.payload.len > fragment_bytes_max) return self.fail(error.SctpFragmentTooLarge);
        if (data.flags & 0xf0 != 0) return error.SctpInvalidDataFlags;
        const distance = data.tsn -% self.cumulative_tsn;
        if (distance == 0x80000000) return error.SctpAmbiguousTsn;
        self.sack_pending = true;
        if (distance == 0 or distance > 0x80000000) return self.duplicate(data.tsn);
        if (distance > slots_max) return .outside_window;
        const bit = @as(u64, 1) << @as(u6, @intCast(distance - 1));
        if (self.seen & bit != 0) return self.duplicate(data.tsn);
        const credit = self.available_bytes();
        if (data.payload.len > credit and (distance != 1 or self.seen == 0)) return .window_full;
        if (data.stream >= self.options.streams) {
            self.record_tsn(bit);
            return .invalid_stream;
        }
        if (data.payload.len > storage_bytes_max - self.buffered_bytes) return .window_full;
        if (distance != 1 and self.free_slots() <= 1) return .window_full;
        const index = self.free_slot() orelse return .window_full;
        @memcpy(self.workspace.fragments[index][0..data.payload.len], data.payload);
        self.slots[index] = .{
            .tsn = data.tsn,
            .ppid = data.ppid,
            .stream = data.stream,
            .sequence = data.stream_sequence,
            .length = @intCast(data.payload.len),
            .flags = data.flags,
            .used = true,
        };
        self.buffered_bytes += @intCast(data.payload.len);
        self.record_tsn(bit);
        self.drain() catch |err| return self.fail(err);
        return .accepted;
    }

    pub fn next_message(self: *Receiver) !?Borrow {
        try self.check_open();
        if (self.borrowed != null) return error.SctpBorrowBusy;
        for (&self.messages, 0..) |*message, index| {
            if (message.state != .ready) continue;
            if (!message.unordered and
                message.sequence != self.expected_sequences[message.stream]) continue;
            if (self.borrow_sequence == std.math.maxInt(u32))
                return self.fail(error.SctpLoanExhausted);
            self.borrow_sequence += 1;
            self.borrowed = @intCast(index);
            message.state = .borrowed;
            return .{
                .bytes = self.workspace.messages[index][0..message.length],
                .token = self.borrow_token(),
                .ppid = message.ppid,
                .stream = message.stream,
                .stream_sequence = message.sequence,
                .unordered = message.unordered,
            };
        }
        return null;
    }

    pub fn release(self: *Receiver, token: u64) !void {
        try self.check_open();
        const index = self.borrowed orelse return error.SctpNoBorrow;
        if (token != self.borrow_token()) return error.SctpStaleBorrow;
        const message = self.messages[index];
        if (!message.unordered)
            self.expected_sequences[message.stream] +%= 1;
        self.buffered_bytes -= message.length;
        std.crypto.secureZero(u8, self.workspace.messages[index][0..message.length]);
        self.messages[index] = .{};
        self.borrowed = null;
        self.drain() catch |err| return self.fail(err);
        const credit = self.available_bytes();
        if ((self.advertised_bytes == 0 and credit != 0) or
            credit >= self.advertised_bytes + window_bytes / 4) self.sack_pending = true;
    }

    pub fn sack(self: *Receiver, output: []u8) !?packet.Input {
        try self.check_open();
        try self.check_buffer(output);
        if (!self.sack_pending) return null;
        var gap_blocks: [chunks.ack_blocks_max]chunks.Gap = undefined;
        const count = try self.gaps(&gap_blocks);
        const credit = self.available_bytes();
        const encoded = try chunks.encode_sack(.{
            .cumulative_tsn = self.cumulative_tsn,
            .receiver_window_bytes = credit,
            .gaps = gap_blocks[0..count],
            .duplicates = self.duplicates[0..self.duplicates_count],
        }, output);
        self.duplicates_count = 0;
        self.sack_pending = false;
        self.advertised_bytes = credit;
        return encoded;
    }

    pub fn available_bytes(self: *const Receiver) u32 {
        const count = self.free_slots();
        const slot_bytes = (count - @min(count, 1)) * fragment_bytes_max;
        const credit = window_bytes - @min(self.buffered_bytes, window_bytes);
        return @min(credit, slot_bytes);
    }

    pub fn begin_reset(self: *Receiver, options: struct { mask: u32, last_tsn: u32 }) !void {
        try self.check_open();
        try reconfiguration.check_mask(options.mask, self.options.streams);
        if (options.last_tsn -% self.cumulative_tsn == 0x80000000)
            return error.SctpAmbiguousTsn;
        if (self.reset_mask != 0) {
            if (self.reset_mask == options.mask and self.reset_tsn == options.last_tsn) return;
            return error.SctpResetBusy;
        }
        self.reset_mask = options.mask;
        self.reset_tsn = options.last_tsn;
    }

    pub fn reset_streams(self: *Receiver, mask: u32) !void {
        try self.check_open();
        if (mask == 0 or mask != self.reset_mask) return error.SctpWrongResetMask;
        const distance = self.reset_tsn -% self.cumulative_tsn;
        if (distance == 0x80000000) return error.SctpAmbiguousTsn;
        if (distance != 0 and distance < 0x80000000) return error.SctpResetPending;
        for (self.messages) |message| {
            if (message.state != .free and mask & (@as(u32, 1) << @intCast(message.stream)) != 0)
                return error.SctpResetBusy;
        }
        for (self.slots) |slot| {
            if (slot.used and mask & (@as(u32, 1) << @intCast(slot.stream)) != 0 and
                !self.deferred(slot)) return error.SctpResetBusy;
        }
        for (self.expected_sequences[0..self.options.streams], 0..) |*sequence, index| {
            if (mask & (@as(u32, 1) << @intCast(index)) != 0) sequence.* = 0;
        }
        self.reset_mask = 0;
        self.drain() catch |err| return self.fail(err);
    }

    pub fn cancel(self: *Receiver) void {
        self.stop(error.SctpCanceled);
    }

    fn duplicate(self: *Receiver, tsn: u32) Admission {
        if (self.duplicates_count < self.duplicates.len) {
            self.duplicates[self.duplicates_count] = tsn;
            self.duplicates_count += 1;
        }
        return .duplicate;
    }

    fn record_tsn(self: *Receiver, bit: u64) void {
        self.seen |= bit;
        while (self.seen & 1 != 0) {
            self.cumulative_tsn +%= 1;
            self.seen >>= 1;
        }
    }

    fn drain(self: *Receiver) !void {
        for (0..slots_max) |_| {
            var progress = false;
            for (&self.messages, 0..) |*message, index| {
                if (message.state != .building) continue;
                const slot = self.find_slot(message.next_tsn) orelse continue;
                if (self.deferred(self.slots[slot])) continue;
                try self.append(.{ .slot = slot, .message = @intCast(index), .first = false });
                progress = true;
            }
            for (self.slots, 0..) |slot, index| {
                if (!slot.used or slot.flags & 2 == 0) continue;
                if (self.deferred(slot)) continue;
                if (slot.flags & 4 == 0 and
                    slot.sequence != self.expected_sequences[slot.stream] and
                    self.free_messages() == 1) continue;
                const message = self.free_message() orelse continue;
                try self.start(.{ .slot = @intCast(index), .message = message });
                progress = true;
            }
            if (!progress) return;
        }
    }

    fn start(self: *Receiver, indices: struct { slot: u8, message: u8 }) !void {
        const slot = self.slots[indices.slot];
        const unordered = slot.flags & 4 != 0;
        if (!unordered) {
            const distance = slot.sequence -% self.expected_sequences[slot.stream];
            if (distance >= 0x8000) return error.SctpInvalidStreamSequence;
            for (self.messages) |message| {
                if (message.state != .free and !message.unordered and
                    message.stream == slot.stream and message.sequence == slot.sequence)
                    return error.SctpFragmentConflict;
            }
        }
        self.messages[indices.message] = .{
            .state = .building,
            .first_tsn = slot.tsn,
            .next_tsn = slot.tsn,
            .stream = slot.stream,
            .sequence = if (unordered) 0 else slot.sequence,
            .ppid = slot.ppid,
            .unordered = unordered,
        };
        try self.append(.{ .slot = indices.slot, .message = indices.message, .first = true });
    }

    fn deferred(self: *const Receiver, slot: Slot) bool {
        if (self.reset_mask & (@as(u32, 1) << @intCast(slot.stream)) == 0) return false;
        const distance = slot.tsn -% self.reset_tsn;
        return distance != 0 and distance < 0x80000000;
    }

    fn append(self: *Receiver, indices: struct { slot: u8, message: u8, first: bool }) !void {
        const slot = self.slots[indices.slot];
        const message = &self.messages[indices.message];
        if ((!indices.first and slot.flags & 2 != 0) or slot.stream != message.stream or
            slot.ppid != message.ppid or (slot.flags & 4 != 0) != message.unordered or
            (!message.unordered and slot.sequence != message.sequence))
            return error.SctpFragmentConflict;
        if (slot.length > message_bytes_max - message.length) return error.SctpMessageTooLarge;
        if (message.length + slot.length == message_bytes_max and slot.flags & 1 == 0)
            return error.SctpMessageTooLarge;
        @memcpy(
            self.workspace.messages[indices.message][message.length..][0..slot.length],
            self.workspace.fragments[indices.slot][0..slot.length],
        );
        message.length += slot.length;
        message.next_tsn +%= 1;
        if (slot.flags & 1 != 0) message.state = .ready;
        self.slots[indices.slot] = .{};
    }

    fn gaps(self: *const Receiver, output: []chunks.Gap) !usize {
        var count: usize = 0;
        for (0..slots_max) |index| {
            if (self.seen & (@as(u64, 1) << @as(u6, @intCast(index))) == 0) continue;
            const offset: u16 = @intCast(index + 1);
            if (count != 0 and output[count - 1].end + 1 == offset) {
                output[count - 1].end = offset;
            } else {
                if (count == output.len) return error.SctpAckBlocksFull;
                output[count] = .{ .start = offset, .end = offset };
                count += 1;
            }
        }
        return count;
    }

    fn free_slot(self: *const Receiver) ?u8 {
        for (self.slots, 0..) |slot, index| if (!slot.used) return @intCast(index);
        return null;
    }

    fn free_slots(self: *const Receiver) u32 {
        var count: u32 = 0;
        for (self.slots) |slot| if (!slot.used) {
            count += 1;
        };
        return count;
    }

    fn free_messages(self: *const Receiver) u8 {
        var count: u8 = 0;
        for (self.messages) |message| if (message.state == .free) {
            count += 1;
        };
        return count;
    }

    fn find_slot(self: *const Receiver, tsn: u32) ?u8 {
        for (self.slots, 0..) |slot, index| {
            if (slot.used and slot.tsn == tsn) return @intCast(index);
        }
        return null;
    }

    fn free_message(self: *const Receiver) ?u8 {
        for (self.messages, 0..) |message, index| {
            if (message.state == .free) return @intCast(index);
        }
        return null;
    }

    fn borrow_token(self: *const Receiver) u64 {
        return @as(u64, self.options.generation) << 32 | self.borrow_sequence;
    }

    fn check_open(self: *const Receiver) !void {
        if (self.failure) |failure| return failure;
    }

    fn check_buffer(self: *const Receiver, bytes: []const u8) !void {
        if (packet.overlap(bytes, std.mem.asBytes(self)) or
            packet.overlap(bytes, std.mem.asBytes(self.workspace))) return error.SctpAliasedBuffer;
    }

    fn fail(self: *Receiver, failure: anyerror) anyerror {
        self.stop(failure);
        return self.failure.?;
    }

    fn stop(self: *Receiver, failure: anyerror) void {
        if (self.failure != null) return;
        self.failure = failure;
        self.borrowed = null;
        self.buffered_bytes = 0;
        self.seen = 0;
        self.reset_mask = 0;
        self.slots = @splat(.{});
        self.messages = @splat(.{});
        std.crypto.secureZero(u8, std.mem.asBytes(self.workspace));
    }
};

const Fixture = struct {
    workspace: *Workspace,
    receiver: Receiver,

    fn init(options: Options) !Fixture {
        const workspace = try std.testing.allocator.create(Workspace);
        errdefer std.testing.allocator.destroy(workspace);
        return .{ .workspace = workspace, .receiver = try Receiver.init(workspace, options) };
    }

    fn deinit(self: *Fixture) void {
        self.receiver.cancel();
        std.testing.allocator.destroy(self.workspace);
    }

    fn put(self: *Fixture, data: chunks.Data) !void {
        try std.testing.expectEqual(Admission.accepted, try self.receiver.receive(data));
    }
};

fn sample_data(tsn: u32, options: struct {
    stream: u16,
    sequence: u16,
    flags: u8,
}, payload: []const u8) chunks.Data {
    return .{
        .tsn = tsn,
        .stream = options.stream,
        .stream_sequence = options.sequence,
        .flags = options.flags,
        .payload = payload,
        .ppid = 53,
    };
}

test "SCTP receive: the chunk statistic saturates and never ends a healthy association" {
    var fixture = try Fixture.init(.{ .initial_tsn = 1, .streams = 1 });
    defer fixture.deinit();
    fixture.receiver.received_chunks = 16777216;
    try fixture.put(sample_data(1, .{ .stream = 0, .sequence = 0, .flags = 3 }, "past budget"));
    fixture.receiver.received_chunks = std.math.maxInt(u32);
    try fixture.put(sample_data(2, .{ .stream = 0, .sequence = 1, .flags = 3 }, "saturated"));
    try std.testing.expectEqual(std.math.maxInt(u32), fixture.receiver.received_chunks);
    try std.testing.expect(fixture.receiver.failure == null);
}

test "SCTP receive: TSN wrap ordered messages and release preserve borrowed bytes" {
    var fixture = try Fixture.init(.{ .initial_tsn = 0xffffffff, .streams = 2, .generation = 7 });
    defer fixture.deinit();
    try fixture.put(sample_data(0xffffffff, .{ .stream = 0, .sequence = 0, .flags = 3 }, "first"));
    const first = (try fixture.receiver.next_message()).?;
    try fixture.put(sample_data(0, .{ .stream = 0, .sequence = 1, .flags = 3 }, "second"));
    try std.testing.expectEqualStrings("first", first.bytes);
    try std.testing.expectError(error.SctpBorrowBusy, fixture.receiver.next_message());
    try std.testing.expectError(error.SctpStaleBorrow, fixture.receiver.release(first.token + 1));
    try fixture.receiver.release(first.token);
    const second = (try fixture.receiver.next_message()).?;
    try std.testing.expectEqualStrings("second", second.bytes);
    try std.testing.expectEqual(@as(u16, 1), second.stream_sequence);
    try std.testing.expectError(error.SctpStaleBorrow, fixture.receiver.release(first.token));
    try fixture.receiver.release(second.token);
    try std.testing.expectEqual(@as(u32, 0), fixture.receiver.cumulative_tsn);
    try std.testing.expectEqual(@as(u32, 0), fixture.receiver.buffered_bytes);
}

test "SCTP receive: deferred reset holds future SSNs and waits for earlier loans across TSN wrap" {
    for ([_]u32{ 10, 0xffffffff }) |last_tsn| {
        var fixture = try Fixture.init(.{ .initial_tsn = last_tsn, .streams = 2 });
        defer fixture.deinit();
        fixture.receiver.expected_sequences[0] = 5;
        fixture.receiver.expected_sequences[1] = 9;
        try fixture.receiver.begin_reset(.{ .mask = 1, .last_tsn = last_tsn });
        try fixture.put(sample_data(last_tsn +% 1, .{
            .stream = 0,
            .sequence = 0,
            .flags = 3,
        }, "after"));
        try std.testing.expect((try fixture.receiver.next_message()) == null);
        try std.testing.expectError(error.SctpResetPending, fixture.receiver.reset_streams(1));
        try fixture.put(sample_data(last_tsn, .{
            .stream = 0,
            .sequence = 5,
            .flags = 3,
        }, "before"));
        const old = (try fixture.receiver.next_message()).?;
        try std.testing.expectEqualStrings("before", old.bytes);
        try std.testing.expectError(error.SctpResetBusy, fixture.receiver.reset_streams(1));
        try fixture.receiver.release(old.token);
        try fixture.receiver.reset_streams(1);
        try std.testing.expectEqual(@as(u16, 9), fixture.receiver.expected_sequences[1]);
        const next = (try fixture.receiver.next_message()).?;
        try std.testing.expectEqualStrings("after", next.bytes);
        try fixture.receiver.release(next.token);
        try std.testing.expectEqual(@as(u32, 0), fixture.receiver.buffered_bytes);
        try std.testing.expectEqual(@as(u32, last_tsn +% 1), fixture.receiver.cumulative_tsn);
    }
}

test "SCTP receive: out of order streams retain receipt after release" {
    var fixture = try Fixture.init(.{ .initial_tsn = 10, .streams = 2 });
    defer fixture.deinit();
    try fixture.put(sample_data(12, .{ .stream = 0, .sequence = 0, .flags = 1 }, "c"));
    try fixture.put(sample_data(11, .{ .stream = 0, .sequence = 0, .flags = 0 }, "b"));
    try fixture.put(sample_data(13, .{ .stream = 1, .sequence = 0, .flags = 3 }, "independent"));
    const independent = (try fixture.receiver.next_message()).?;
    try std.testing.expectEqual(@as(u16, 1), independent.stream);
    try fixture.receiver.release(independent.token);
    try std.testing.expectEqual(
        Admission.duplicate,
        try fixture.receiver.receive(sample_data(13, .{
            .stream = 1,
            .sequence = 0,
            .flags = 3,
        }, "again")),
    );
    var output: [512]u8 = undefined;
    const sack = try chunks.decode_sack((try fixture.receiver.sack(&output)).?);
    try std.testing.expectEqual(@as(u32, 9), sack.cumulative_tsn);
    try std.testing.expectEqual(chunks.Gap{ .start = 2, .end = 4 }, try sack.gap(0));
    try fixture.put(sample_data(10, .{ .stream = 0, .sequence = 0, .flags = 2 }, "a"));
    const message = (try fixture.receiver.next_message()).?;
    try std.testing.expectEqualStrings("abc", message.bytes);
    try std.testing.expectEqual(@as(u32, 13), fixture.receiver.cumulative_tsn);
    try fixture.receiver.release(message.token);
    try std.testing.expect((try fixture.receiver.next_message()) == null);
}

test "SCTP receive: sequence wrap and unordered SSNs preserve ordering" {
    var fixture = try Fixture.init(.{ .initial_tsn = 1, .streams = 1 });
    defer fixture.deinit();
    try fixture.put(sample_data(1, .{ .stream = 0, .sequence = 11, .flags = 6 }, "a"));
    try fixture.put(sample_data(2, .{ .stream = 0, .sequence = 22, .flags = 4 }, "b"));
    try fixture.put(sample_data(3, .{ .stream = 0, .sequence = 65535, .flags = 5 }, "c"));
    const unordered = (try fixture.receiver.next_message()).?;
    try std.testing.expect(unordered.unordered);
    try std.testing.expectEqualStrings("abc", unordered.bytes);
    try fixture.receiver.release(unordered.token);
    try std.testing.expectEqual(@as(u16, 0), fixture.receiver.expected_sequences[0]);
    fixture.receiver.expected_sequences[0] = 65535;
    try fixture.put(sample_data(5, .{ .stream = 0, .sequence = 0, .flags = 3 }, "next"));
    try std.testing.expect((try fixture.receiver.next_message()) == null);
    try fixture.put(sample_data(4, .{ .stream = 0, .sequence = 65535, .flags = 3 }, "last"));
    const last = (try fixture.receiver.next_message()).?;
    try std.testing.expectEqualStrings("last", last.bytes);
    try fixture.receiver.release(last.token);
    const next = (try fixture.receiver.next_message()).?;
    try std.testing.expectEqualStrings("next", next.bytes);
    try fixture.receiver.release(next.token);
}

test "SCTP receive: a reserved message slot permits missing earlier ordered message" {
    var fixture = try Fixture.init(.{ .initial_tsn = 10, .streams = 1 });
    defer fixture.deinit();
    for (1..5) |sequence| try fixture.put(sample_data(@intCast(10 + sequence), .{
        .stream = 0,
        .sequence = @intCast(sequence),
        .flags = 3,
    }, "later"));
    try std.testing.expect((try fixture.receiver.next_message()) == null);
    try std.testing.expectEqual(@as(u8, 1), fixture.receiver.free_messages());
    try fixture.put(sample_data(10, .{ .stream = 0, .sequence = 0, .flags = 3 }, "first"));
    for (0..5) |sequence| {
        const message = (try fixture.receiver.next_message()).?;
        try std.testing.expectEqual(@as(u16, @intCast(sequence)), message.stream_sequence);
        try fixture.receiver.release(message.token);
    }
    try std.testing.expectEqual(@as(u32, 0), fixture.receiver.buffered_bytes);
}

test "SCTP receive: zero window retains missing earlier TSN without acknowledging newer data" {
    var fixture = try Fixture.init(.{ .initial_tsn = 100, .streams = 1 });
    defer fixture.deinit();
    const payload: [fragment_bytes_max]u8 = @splat('x');
    for (1..5) |sequence| {
        for (0..8) |fragment| {
            const flags: u8 = if (fragment == 0) 2 else if (fragment == 7) 1 else 0;
            const tsn: u32 = @intCast(101 + (sequence - 1) * 8 + fragment);
            try fixture.put(sample_data(tsn, .{
                .stream = 0,
                .sequence = @intCast(sequence),
                .flags = flags,
            }, &payload));
        }
    }
    try std.testing.expectEqual(@as(u32, 0), fixture.receiver.available_bytes());
    try std.testing.expectEqual(
        Admission.window_full,
        try fixture.receiver.receive(sample_data(133, .{
            .stream = 0,
            .sequence = 5,
            .flags = 3,
        }, "new")),
    );
    try fixture.put(sample_data(100, .{ .stream = 0, .sequence = 0, .flags = 3 }, &payload));
    try std.testing.expectEqual(@as(u32, 132), fixture.receiver.cumulative_tsn);
    try std.testing.expectEqual(
        Admission.window_full,
        try fixture.receiver.receive(sample_data(133, .{
            .stream = 0,
            .sequence = 5,
            .flags = 3,
        }, "new")),
    );
    var output: [512]u8 = undefined;
    const zero = try chunks.decode_sack((try fixture.receiver.sack(&output)).?);
    try std.testing.expectEqual(@as(u32, 0), zero.receiver_window_bytes);
    for (0..5) |sequence| {
        const message = (try fixture.receiver.next_message()).?;
        try std.testing.expectEqual(@as(u16, @intCast(sequence)), message.stream_sequence);
        try fixture.receiver.release(message.token);
    }
    const opened = try chunks.decode_sack((try fixture.receiver.sack(&output)).?);
    try std.testing.expectEqual(@as(u32, window_bytes), opened.receiver_window_bytes);
    try std.testing.expectEqual(@as(u32, 132), opened.cumulative_tsn);
}

test "SCTP receive: maximum complete message is borrowable and incomplete overrun fails closed" {
    const payload: [fragment_bytes_max]u8 = @splat('v');
    for ([_]bool{ true, false }) |complete| {
        var fixture = try Fixture.init(.{ .initial_tsn = 0, .streams = 1 });
        defer fixture.deinit();
        for (0..message_bytes_max / fragment_bytes_max) |fragment| {
            const flags: u8 = if (fragment == 0) 2 else if (fragment == 31 and complete) 1 else 0;
            const received = fixture.receiver.receive(sample_data(@intCast(fragment), .{
                .stream = 0,
                .sequence = 0,
                .flags = flags,
            }, &payload));
            if (fragment == 31 and !complete) {
                try std.testing.expectError(error.SctpMessageTooLarge, received);
            } else try std.testing.expectEqual(Admission.accepted, try received);
        }
        if (complete) {
            const message = (try fixture.receiver.next_message()).?;
            try std.testing.expectEqual(@as(usize, message_bytes_max), message.bytes.len);
            try std.testing.expect(std.mem.allEqual(u8, message.bytes, 'v'));
            try fixture.receiver.release(message.token);
        } else {
            try std.testing.expect(std.mem.allEqual(u8, std.mem.asBytes(fixture.workspace), 0));
            try std.testing.expectError(error.SctpMessageTooLarge, fixture.receiver.next_message());
        }
    }
}

test "SCTP receive: invalid streams and maximum SACK blocks" {
    var fixture = try Fixture.init(.{ .initial_tsn = 1, .streams = 1 });
    defer fixture.deinit();
    for (0..32) |index| {
        const tsn: u32 = @intCast(2 + index * 2);
        try std.testing.expectEqual(
            Admission.invalid_stream,
            try fixture.receiver.receive(sample_data(tsn, .{
                .stream = 2,
                .sequence = 0,
                .flags = 3,
            }, "x")),
        );
        try std.testing.expectEqual(
            Admission.duplicate,
            try fixture.receiver.receive(sample_data(tsn, .{
                .stream = 2,
                .sequence = 0,
                .flags = 3,
            }, "x")),
        );
    }
    var output: [512]u8 = undefined;
    try std.testing.expectError(error.BufferTooSmall, fixture.receiver.sack(output[0..12]));
    const sack = try chunks.decode_sack((try fixture.receiver.sack(&output)).?);
    try std.testing.expectEqual(@as(usize, 32 * 4), sack.gaps_bytes.len);
    try std.testing.expectEqual(@as(usize, 32 * 4), sack.duplicates_bytes.len);
    try std.testing.expectEqual(@as(u32, 0), sack.cumulative_tsn);
    try std.testing.expectEqual(
        Admission.outside_window,
        try fixture.receiver.receive(sample_data(65, .{
            .stream = 0,
            .sequence = 0,
            .flags = 3,
        }, "x")),
    );
    try std.testing.expectError(
        error.SctpAmbiguousTsn,
        fixture.receiver.receive(sample_data(0x80000000, .{
            .stream = 0,
            .sequence = 0,
            .flags = 3,
        }, "x")),
    );
}

test "SCTP receive: fragment metadata conflict clears retained bytes and preserves failure" {
    for (0..4) |kind| {
        var fixture = try Fixture.init(.{ .initial_tsn = 1, .streams = 2 });
        defer fixture.deinit();
        try fixture.put(sample_data(1, .{ .stream = 0, .sequence = 0, .flags = 2 }, "first"));
        var next = sample_data(2, .{ .stream = 0, .sequence = 0, .flags = 1 }, "last");
        switch (kind) {
            0 => next.ppid = 51,
            1 => next.stream = 1,
            2 => next.stream_sequence = 1,
            3 => next.flags = 3,
            else => return error.TestUnexpectedResult,
        }
        try std.testing.expectError(error.SctpFragmentConflict, fixture.receiver.receive(next));
        fixture.receiver.cancel();
        try std.testing.expect(std.mem.allEqual(u8, std.mem.asBytes(fixture.workspace), 0));
        try std.testing.expectError(error.SctpFragmentConflict, fixture.receiver.next_message());
    }
}

test "SCTP receive: alias guards and stale release cannot mutate a new borrow generation" {
    var fixture = try Fixture.init(.{ .initial_tsn = 1, .streams = 1, .generation = 7 });
    defer fixture.deinit();
    try std.testing.expectError(
        error.SctpAliasedBuffer,
        fixture.receiver.receive(sample_data(1, .{
            .stream = 0,
            .sequence = 0,
            .flags = 3,
        }, fixture.workspace.fragments[0][0..1])),
    );
    try fixture.put(sample_data(1, .{ .stream = 0, .sequence = 0, .flags = 3 }, "old"));
    const old = (try fixture.receiver.next_message()).?;
    fixture.receiver.cancel();
    fixture.receiver = try Receiver.init(fixture.workspace, .{
        .initial_tsn = 1,
        .streams = 1,
        .generation = 8,
    });
    try fixture.put(sample_data(1, .{ .stream = 0, .sequence = 0, .flags = 3 }, "new"));
    const current = (try fixture.receiver.next_message()).?;
    try std.testing.expectError(error.SctpStaleBorrow, fixture.receiver.release(old.token));
    try std.testing.expectEqualStrings("new", current.bytes);
    try fixture.receiver.release(current.token);
}

test "SCTP receive: hostile chunks keep receipt storage loans and accounting bounded fuzz" {
    try std.testing.fuzz({}, fuzz_receiver, .{});
}

fn fuzz_receiver(_: void, smith: *std.testing.Smith) !void {
    const initial = smith.value(u32);
    var fixture = try Fixture.init(.{ .initial_tsn = initial, .streams = 3 });
    defer fixture.deinit();
    var payload: [fragment_bytes_max]u8 = undefined;
    var output: [512]u8 = undefined;
    for (0..64) |_| {
        const length = smith.index(payload.len + 1);
        @memset(payload[0..length], smith.value(u8));
        const input = sample_data(initial +% @as(u32, @intCast(smith.index(70))), .{
            .stream = @intCast(smith.index(5)),
            .sequence = @intCast(smith.index(8)),
            .flags = @intCast(smith.index(16)),
        }, payload[0..length]);
        _ = fixture.receiver.receive(input) catch {};
        try check_accounting(&fixture.receiver);
        if (fixture.receiver.failure != null) break;
        if (fixture.receiver.borrowed != null) {
            if (smith.value(bool))
                try fuzz_release(&fixture.receiver, fixture.receiver.borrow_token());
        } else if (try fixture.receiver.next_message()) |loan| {
            try std.testing.expect(loan.bytes.len <= message_bytes_max);
            if (smith.value(bool)) try fuzz_release(&fixture.receiver, loan.token);
        }
        try check_accounting(&fixture.receiver);
        if (fixture.receiver.failure != null) break;
        if (try fixture.receiver.sack(&output)) |encoded| {
            const ack = try chunks.decode_sack(encoded);
            try std.testing.expect(ack.receiver_window_bytes <= window_bytes);
            try std.testing.expect(ack.gaps_bytes.len / 4 <= chunks.ack_blocks_max);
        }
        try check_accounting(&fixture.receiver);
    }
}

fn fuzz_release(receiver: *Receiver, token: u64) !void {
    receiver.release(token) catch |err| {
        try std.testing.expectEqual(@as(?anyerror, err), receiver.failure);
    };
}

test "SCTP receive: release rejects deferred sequence conflict and erases state" {
    var fixture = try Fixture.init(.{ .initial_tsn = 0, .streams = 1 });
    defer fixture.deinit();
    for (0..3) |index| try fixture.put(sample_data(@intCast(index), .{
        .stream = 0,
        .sequence = @intCast(index),
        .flags = 3,
    }, "valid"));
    try fixture.put(sample_data(3, .{ .stream = 0, .sequence = 1, .flags = 3 }, "conflict"));
    const loan = (try fixture.receiver.next_message()).?;
    try std.testing.expectError(error.SctpFragmentConflict, fixture.receiver.release(loan.token));
    try std.testing.expect(std.mem.allEqual(u8, std.mem.asBytes(fixture.workspace), 0));
}

fn check_accounting(receiver: *const Receiver) !void {
    var bytes: u32 = 0;
    var borrowed: u32 = 0;
    for (receiver.slots) |slot| {
        if (!slot.used) continue;
        try std.testing.expect(slot.length <= fragment_bytes_max);
        try std.testing.expect(slot.stream < receiver.options.streams);
        bytes += slot.length;
    }
    for (receiver.messages) |message| {
        if (message.state == .free) continue;
        try std.testing.expect(message.length <= message_bytes_max);
        try std.testing.expect(message.stream < receiver.options.streams);
        bytes += message.length;
        if (message.state == .borrowed) borrowed += 1;
    }
    try std.testing.expectEqual(receiver.buffered_bytes, bytes);
    try std.testing.expect(bytes <= storage_bytes_max);
    try std.testing.expectEqual(@as(u32, if (receiver.borrowed == null) 0 else 1), borrowed);
    try std.testing.expectEqual(@as(u64, 0), receiver.seen & 1);
}

test "SCTP receive: ordered delivery matches independent shuffled message model fuzz" {
    try std.testing.fuzz({}, fuzz_ordered, .{});
}

fn fuzz_ordered(_: void, smith: *std.testing.Smith) !void {
    const initial = smith.value(u32);
    var fixture = try Fixture.init(.{ .initial_tsn = initial, .streams = 1 });
    defer fixture.deinit();
    const count = 1 + smith.index(4);
    var order: [4]u8 = .{ 0, 1, 2, 3 };
    for (0..count) |index| {
        const other = smith.index(count);
        std.mem.swap(u8, &order[index], &order[other]);
    }
    var payloads: [4][128]u8 = undefined;
    var lengths: [4]u8 = undefined;
    for (0..count) |index| {
        lengths[index] = @intCast(1 + smith.index(127));
        @memset(&payloads[index], @intCast(index));
    }
    for (order[0..count]) |index| {
        const input = sample_data(initial +% index, .{
            .stream = 0,
            .sequence = index,
            .flags = 3,
        }, payloads[index][0..lengths[index]]);
        try fixture.put(input);
        if (smith.value(bool)) try std.testing.expectEqual(
            Admission.duplicate,
            try fixture.receiver.receive(input),
        );
    }
    for (0..count) |index| {
        const loan = (try fixture.receiver.next_message()).?;
        try std.testing.expectEqual(@as(u16, @intCast(index)), loan.stream_sequence);
        try std.testing.expectEqualSlices(u8, payloads[index][0..lengths[index]], loan.bytes);
        try fixture.receiver.release(loan.token);
    }
    try std.testing.expectEqual(@as(u32, 0), fixture.receiver.buffered_bytes);
}
