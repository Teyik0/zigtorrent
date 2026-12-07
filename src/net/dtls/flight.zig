const std = @import("std");
const fragments = @import("fragments.zig");
const keys = @import("keys.zig");

pub const bytes_max = 65536;
pub const items_max = 8;
pub const timeout_ms_max = 120000;
pub const retransmissions_max = 16;
pub const Workspace = struct { bytes: [bytes_max]u8 };
pub const Protection = enum { plaintext, encrypted };
pub const State = enum { preparing, sending, waiting, closed };
pub const Output = struct { kind: u8, protection: Protection, bytes: []const u8 };
const Item = struct {
    offset: u32,
    length: u32,
    sequence: u16,
    handshake_kind: u8,
    protection: Protection,
    kind: u8,
};

pub const Flight = struct {
    workspace: *Workspace,
    items: [items_max]Item = undefined,
    item_count: u8 = 0,
    used_bytes: u32 = 0,
    cursor: u8 = 0,
    fragment_offset: u32 = 0,
    state: State = .preparing,
    failure: ?anyerror = null,
    last_ms: u64 = 0,
    deadline_ms: u64 = 0,
    retry_at_ms: u64 = 0,
    sent_at_ms: u64 = 0,
    retry_ms: u32 = 1000,
    retransmissions: u8 = 0,
    timeouts: u8 = 0,
    peer_retransmissions: u8 = 0,
    finished_retained: bool = false,

    pub fn init(workspace: *Workspace) Flight {
        return .{ .workspace = workspace };
    }

    pub fn append(self: *Flight, options: struct {
        message: fragments.Message,
        protection: Protection,
    }) !void {
        try fragments.validate(.{
            .kind = options.message.kind,
            .sequence = options.message.sequence,
            .total_bytes = std.math.cast(u32, options.message.body.len) orelse
                return error.DtlsHandshakeTooLarge,
            .offset_bytes = 0,
            .body = options.message.body,
        });
        try self.insert(.{
            .kind = 22,
            .handshake_kind = options.message.kind,
            .sequence = options.message.sequence,
            .protection = options.protection,
            .offset = self.used_bytes,
            .length = @intCast(options.message.body.len),
        }, options.message.body);
    }

    pub fn append_change_cipher_spec(self: *Flight) !void {
        try self.insert(.{
            .kind = 20,
            .handshake_kind = 0,
            .sequence = 0,
            .protection = .plaintext,
            .offset = self.used_bytes,
            .length = 1,
        }, "\x01");
    }

    fn insert(self: *Flight, item: Item, body: []const u8) !void {
        if (self.failure) |failure| return failure;
        if (self.state != .preparing) return error.DtlsFlightBusy;
        if (self.item_count == self.items.len) return error.DtlsFlightItemsFull;
        if (body.len > bytes_max - self.used_bytes) return error.DtlsFlightBytesFull;
        if (keys.overlap(body, std.mem.asBytes(self)) or
            keys.overlap(body, std.mem.asBytes(self.workspace))) return error.DtlsAliasedBuffer;
        @memcpy(self.workspace.bytes[self.used_bytes..][0..body.len], body);
        self.items[self.item_count] = item;
        self.item_count += 1;
        self.used_bytes += @intCast(body.len);
    }

    pub fn begin(self: *Flight, options: struct { now_ms: u64, deadline_ms: u64 }) !void {
        if (self.failure) |failure| return failure;
        if (self.state != .preparing) return error.DtlsFlightBusy;
        if (self.item_count == 0) return error.DtlsEmptyFlight;
        if (options.deadline_ms <= options.now_ms or
            options.deadline_ms - options.now_ms > timeout_ms_max or
            options.now_ms > std.math.maxInt(u64) - timeout_ms_max * 2)
            return error.DtlsInvalidDeadline;
        self.deadline_ms = options.deadline_ms;
        self.last_ms = options.now_ms;
        self.state = .sending;
    }

    pub fn retain_finished(self: *Flight, now_ms: u64) !void {
        try self.advance(now_ms);
        if (self.state != .waiting) return error.DtlsFlightBusy;
        if (now_ms > std.math.maxInt(u64) - 240000) return error.DtlsInvalidDeadline;
        self.finished_retained = true;
        self.deadline_ms = now_ms + 240000;
    }

    pub fn poll(self: *Flight, now_ms: u64, output: []u8) !?Output {
        try self.advance(now_ms);
        if (self.state != .sending) return null;
        if (keys.overlap(output, std.mem.asBytes(self)) or
            keys.overlap(output, std.mem.asBytes(self.workspace))) return error.DtlsAliasedBuffer;
        const item = self.items[self.cursor];
        const remaining = item.length - self.fragment_offset;
        var count: u32 = 0;
        var bytes: []const u8 = undefined;
        if (item.kind == 20) {
            if (output.len == 0) return error.BufferTooSmall;
            output[0] = 1;
            count = 1;
            bytes = output[0..1];
        } else {
            if (output.len < fragments.header_bytes or
                (remaining != 0 and output.len == fragments.header_bytes))
                return error.BufferTooSmall;
            count = @intCast(@min(remaining, output.len - fragments.header_bytes));
            const offset = item.offset + self.fragment_offset;
            bytes = try fragments.encode(.{
                .kind = item.handshake_kind,
                .sequence = item.sequence,
                .total_bytes = item.length,
                .offset_bytes = self.fragment_offset,
                .body = self.workspace.bytes[offset..][0..count],
            }, output);
        }
        self.fragment_offset += count;
        if (self.fragment_offset == item.length) {
            self.fragment_offset = 0;
            self.cursor += 1;
            if (self.cursor == self.item_count) {
                self.state = .waiting;
                self.sent_at_ms = now_ms;
                self.retry_at_ms = if (self.finished_retained)
                    self.deadline_ms
                else
                    now_ms + self.retry_ms;
            }
        }
        return .{ .kind = item.kind, .protection = item.protection, .bytes = bytes };
    }

    fn advance(self: *Flight, now_ms: u64) !void {
        if (self.failure) |failure| return failure;
        if (self.state == .preparing) return error.DtlsFlightNotStarted;
        if (now_ms < self.last_ms) return error.ClockWentBackwards;
        if (self.finished_retained and now_ms >= self.deadline_ms) {
            self.cancel(error.DtlsClosed);
            return;
        }
        if (now_ms >= self.deadline_ms) {
            self.cancel(error.DtlsHandshakeTimeout);
            return error.DtlsHandshakeTimeout;
        }
        self.last_ms = now_ms;
        if (!self.finished_retained and self.state == .waiting and now_ms >= self.retry_at_ms) {
            try self.retransmit(true);
        }
    }

    pub fn peer_retransmitted(self: *Flight, now_ms: u64) !bool {
        const before = self.retransmissions;
        try self.advance(now_ms);
        if (self.retransmissions != before) return true;
        if (self.state != .waiting or now_ms - self.sent_at_ms < 1000) return false;
        if (self.peer_retransmissions == retransmissions_max) return false;
        self.peer_retransmissions += 1;
        try self.retransmit(false);
        return true;
    }

    fn retransmit(self: *Flight, timed_out: bool) !void {
        if (timed_out) {
            if (self.timeouts == retransmissions_max) {
                self.cancel(error.DtlsFlightRetryLimit);
                return error.DtlsFlightRetryLimit;
            }
            self.timeouts += 1;
            self.retry_ms = @min(60000, self.retry_ms * 2);
        }
        self.retransmissions += 1;
        self.cursor = 0;
        self.fragment_offset = 0;
        self.state = .sending;
    }

    pub fn cancel(self: *Flight, failure: anyerror) void {
        if (self.failure == null) self.failure = failure;
        self.state = .closed;
        std.crypto.secureZero(u8, self.workspace.bytes[0..self.used_bytes]);
    }
};

test "DTLS flight: complete retransmission refragments with stable handshake and fresh records" {
    const record = @import("record.zig");
    var workspace: Workspace = undefined;
    var flight = Flight.init(&workspace);
    try flight.append(.{
        .message = .{ .kind = 20, .sequence = 3, .body = "finished" },
        .protection = .encrypted,
    });
    try flight.begin(.{ .now_ms = 0, .deadline_ms = 10000 });
    var fragment: [128]u8 = undefined;
    var wire: [128]u8 = undefined;
    var sender = try record.Sender.init(.{ .key = @splat(1), .iv = @splat(2) }, 1);
    const first = (try flight.poll(0, &fragment)).?;
    const first_record = try sender.seal(first.kind, first.bytes, &wire);
    const first_sequence = (try record.parse(first_record)).header.sequence;
    try std.testing.expect((try flight.poll(999, &fragment)) == null);
    const retry = (try flight.poll(1000, fragment[0..16])).?;
    const retry_record = try sender.seal(retry.kind, retry.bytes, &wire);
    try std.testing.expect((try record.parse(retry_record)).header.sequence != first_sequence);
    const parsed = try fragments.parse(retry.bytes);
    try std.testing.expectEqual(@as(u16, 3), parsed.sequence);
    try std.testing.expectEqualStrings("fini", parsed.body);
    const tail = try fragments.parse((try flight.poll(1000, fragment[0..16])).?.bytes);
    try std.testing.expectEqualStrings("shed", tail.body);
    try std.testing.expectEqual(@as(u32, 2000), flight.retry_ms);
    try std.testing.expectEqual(@as(u64, 3000), flight.retry_at_ms);
}

test "DTLS flight: ChangeCipherSpec and empty handshake share the retained flight" {
    var workspace: Workspace = undefined;
    var flight = Flight.init(&workspace);
    try flight.append_change_cipher_spec();
    try flight.append(.{
        .message = .{ .kind = 14, .sequence = 1, .body = "" },
        .protection = .plaintext,
    });
    try flight.begin(.{ .now_ms = 10, .deadline_ms = 10000 });
    var output: [128]u8 = undefined;
    const first = (try flight.poll(10, &output)).?;
    try std.testing.expectEqual(@as(u8, 20), first.kind);
    try std.testing.expectEqualStrings("\x01", first.bytes);
    const done = try fragments.parse((try flight.poll(10, &output)).?.bytes);
    try std.testing.expectEqual(@as(u8, 14), done.kind);
    try std.testing.expectEqual(State.waiting, flight.state);
    try std.testing.expectEqual(@as(u8, 20), (try flight.poll(1010, &output)).?.kind);
}

test "DTLS flight: deadline cancellation clock and capacity failures preserve pending output" {
    var workspace: Workspace = undefined;
    var flight = Flight.init(&workspace);
    try flight.append(.{
        .message = .{ .kind = 1, .sequence = 0, .body = "hello" },
        .protection = .plaintext,
    });
    try flight.begin(.{ .now_ms = 10, .deadline_ms = 1000 });
    var output: [128]u8 = undefined;
    try std.testing.expectError(error.BufferTooSmall, flight.poll(10, output[0..12]));
    try std.testing.expectEqual(@as(u8, 0), flight.cursor);
    try std.testing.expectEqual(@as(u32, 0), flight.fragment_offset);
    try std.testing.expectError(error.ClockWentBackwards, flight.poll(9, &output));
    _ = try flight.poll(10, &output);
    try std.testing.expectError(error.DtlsHandshakeTimeout, flight.poll(1000, &output));
    try std.testing.expectError(error.DtlsHandshakeTimeout, flight.poll(10, &output));
    try std.testing.expect(std.mem.allEqual(u8, workspace.bytes[0..5], 0));
}

test "DTLS flight: byte and item limits reject without growing or replacing earlier messages" {
    var workspace: Workspace = undefined;
    var flight = Flight.init(&workspace);
    const body: [fragments.message_bytes_max]u8 = @splat(0x5a);
    for (0..2) |sequence| try flight.append(.{
        .message = .{ .kind = 11, .sequence = @intCast(sequence), .body = &body },
        .protection = .plaintext,
    });
    try std.testing.expectError(error.DtlsFlightBytesFull, flight.append_change_cipher_spec());
    try std.testing.expectEqual(@as(u8, 2), flight.item_count);
    flight = Flight.init(&workspace);
    for (0..items_max) |_| try flight.append_change_cipher_spec();
    try std.testing.expectError(error.DtlsFlightItemsFull, flight.append_change_cipher_spec());
    try std.testing.expectEqual(@as(u32, items_max), flight.used_bytes);
}

test "DTLS flight: duplicate peer flights are paced bounded and cannot extend the deadline" {
    var workspace: Workspace = undefined;
    var flight = Flight.init(&workspace);
    try flight.append_change_cipher_spec();
    try flight.begin(.{ .now_ms = 0, .deadline_ms = timeout_ms_max });
    flight.retry_ms = 30000;
    var output: [1]u8 = undefined;
    _ = try flight.poll(0, &output);
    try std.testing.expect(!try flight.peer_retransmitted(999));
    try std.testing.expect(try flight.peer_retransmitted(1000));
    _ = try flight.poll(1000, &output);
    for (1..16) |step| {
        const now_ms: u64 = @intCast((step + 1) * 1000);
        try std.testing.expect(try flight.peer_retransmitted(now_ms));
        _ = try flight.poll(now_ms, &output);
    }
    try std.testing.expect(!try flight.peer_retransmitted(17000));
    try std.testing.expectEqual(State.waiting, flight.state);
    try std.testing.expect(flight.failure == null);
    try std.testing.expectEqual(@as(u8, 0), flight.timeouts);
    try std.testing.expect(try flight.peer_retransmitted(46000));
    try std.testing.expectEqual(@as(u8, 1), flight.timeouts);
    try std.testing.expect(flight.failure == null);
    try std.testing.expectEqual(@as(u64, timeout_ms_max), flight.deadline_ms);
}

test "DTLS primitives: encrypted loss and smaller MTU reassemble each message once" {
    const record = @import("record.zig");
    var flight_workspace: Workspace = undefined;
    var reassembly_workspace: fragments.Workspace = undefined;
    var flight = Flight.init(&flight_workspace);
    var reassembler = fragments.Reassembler.init(&reassembly_workspace, 0);
    const material: keys.Material = .{ .key = @splat(1), .iv = @splat(2) };
    var sender = try record.Sender.init(material, 1);
    var receiver = try record.Receiver.init(material, 1);
    try flight.append(.{
        .message = .{ .kind = 11, .sequence = 0, .body = "abcdefgh" },
        .protection = .encrypted,
    });
    try flight.append(.{
        .message = .{ .kind = 14, .sequence = 1, .body = "" },
        .protection = .encrypted,
    });
    try flight.begin(.{ .now_ms = 0, .deadline_ms = 10000 });
    var fragment: [16]u8 = undefined;
    var wire: [128]u8 = undefined;
    var plaintext: [128]u8 = undefined;
    var processed: u16 = 0;
    for (0..2) |phase| {
        for (0..8) |packet| {
            const output = try flight.poll(
                @intCast(phase * 1000),
                fragment[0 .. 16 - phase],
            ) orelse break;
            const encoded = try sender.seal(output.kind, output.bytes, &wire);
            if (phase == 0 and packet == 0) continue;
            const opened = try receiver.open(encoded, &plaintext);
            _ = try reassembler.feed(opened.bytes);
            while (try reassembler.peek()) |message| {
                try std.testing.expectEqual(processed, message.sequence);
                try std.testing.expectEqualStrings(
                    if (processed == 0) "abcdefgh" else "",
                    message.body,
                );
                processed += 1;
                try reassembler.release();
            }
        }
    }
    try std.testing.expectEqual(@as(u16, 2), processed);
    try std.testing.expectEqual(@as(u64, 7), sender.sequence);
    try std.testing.expectEqual(@as(u64, 6), receiver.accepted);
}

test "DTLS flight: retained Finished retries near clock maximum do not schedule unused timers" {
    var workspace: Workspace = undefined;
    var flight = Flight.init(&workspace);
    const start_ms = std.math.maxInt(u64) - 240000;
    try flight.append(.{
        .message = .{ .kind = 20, .sequence = 0, .body = "finished" },
        .protection = .encrypted,
    });
    try flight.begin(.{ .now_ms = start_ms, .deadline_ms = start_ms + 1 });
    var output: [128]u8 = undefined;
    _ = (try flight.poll(start_ms, &output)).?;
    try flight.retain_finished(start_ms);
    const retry_ms = std.math.maxInt(u64) - 1;
    try std.testing.expect(try flight.peer_retransmitted(retry_ms));
    _ = (try flight.poll(retry_ms, &output)).?;
    try std.testing.expectEqual(std.math.maxInt(u64), flight.retry_at_ms);
    try std.testing.expectEqual(@as(?Output, null), try flight.poll(std.math.maxInt(u64), &output));
    try std.testing.expectEqual(State.closed, flight.state);
}
