const std = @import("std");
const packet = @import("packet.zig");
const send = @import("send.zig");

pub const Phase = enum { established, pending, sent, received, ack_sent, closed };
pub const Options = struct { now_ms: u64, timeout_ms: u32 = 300000 };
pub const Progress = struct {
    now_ms: u64,
    cumulative_tsn: u32,
    outbound_drained: bool,
    inbound_drained: bool,
    rto_ms: u32,
};
pub const Input = struct { chunk: packet.Input, now_ms: u64 };
pub const Feed = struct { acked: ?send.AckResult = null };

pub const Controller = struct {
    options: Options,
    phase: Phase = .established,
    last_ms: u64,
    deadline_ms: ?u64 = null,
    retry_at_ms: u64 = 0,
    rto_ms: u32 = 1000,
    transmissions: u32 = 0,
    sent_chunks: u32 = 0,
    timeout_errors: u8 = 0,
    retransmitted: u32 = 0,
    received_chunks: u32 = 0,
    complete_pending: bool = false,
    complete_reflected: bool = false,
    immediate: bool = false,
    failure: ?anyerror = null,

    pub fn init(options: Options) !Controller {
        if (options.timeout_ms == 0 or options.timeout_ms > 3600000)
            return error.SctpInvalidTimeout;
        if (options.now_ms > std.math.maxInt(u64) - 3600000) return error.SctpClockOverflow;
        return .{ .options = options, .last_ms = options.now_ms };
    }

    pub fn request(self: *Controller, now_ms: u64) !void {
        try self.advance(now_ms);
        if (self.phase == .closed) return error.SctpClosed;
        if (self.phase != .established) return;
        self.phase = .pending;
        self.deadline_ms = now_ms + self.options.timeout_ms;
    }

    pub fn accepts_user_data(self: *const Controller) bool {
        return self.failure == null and self.phase == .established;
    }

    pub fn receive(self: *Controller, input: Input, sender: *send.Sender) !Feed {
        try self.advance(input.now_ms);
        try self.check_buffer(input.chunk.value);
        try validate(input.chunk);
        if (self.received_chunks == 65536) return self.fail(error.SctpShutdownBudgetExhausted);
        self.received_chunks += 1;
        switch (input.chunk.kind) {
            7 => {
                if (self.phase == .closed) return .{};
                const acked = try sender.acknowledge_cumulative(.{
                    .cumulative_tsn = std.mem.readInt(u32, input.chunk.value[0..4], .big),
                    .now_ms = input.now_ms,
                });
                if (self.deadline_ms == null)
                    self.deadline_ms = input.now_ms + self.options.timeout_ms;
                if (self.phase == .ack_sent) {
                    self.immediate = true;
                } else self.phase = .received;
                return .{ .acked = acked };
            },
            8 => {
                if (self.phase == .sent or self.phase == .ack_sent or self.phase == .closed) {
                    self.complete_reflected = self.phase == .closed;
                    self.complete_pending = true;
                    self.phase = .closed;
                }
            },
            14 => if (self.phase == .ack_sent) {
                self.phase = .closed;
            },
            else => return error.SctpUnexpectedChunk,
        }
        return .{};
    }

    pub fn peer_activity(self: *Controller, options: struct {
        now_ms: u64,
        rto_ms: u32,
        data: bool,
    }) !void {
        try self.advance(options.now_ms);
        try check_rto(options.rto_ms);
        if (self.phase != .sent) return;
        self.timeout_errors = 0;
        self.rto_ms = options.rto_ms;
        self.retry_at_ms = options.now_ms + self.rto_ms;
        if (options.data) self.immediate = true;
    }

    pub fn poll(self: *Controller, progress: Progress, output: []u8) !?packet.Input {
        try self.check_buffer(output);
        if (output.len < 4) return error.BufferTooSmall;
        try self.advance(progress.now_ms);
        try check_rto(progress.rto_ms);
        if (self.complete_pending) {
            if (self.sent_chunks == 65536) return self.fail(error.SctpShutdownBudgetExhausted);
            self.sent_chunks += 1;
            self.complete_pending = false;
            return .{ .kind = 14, .flags = @intFromBool(self.complete_reflected), .value = "" };
        }
        if ((self.phase == .pending or self.phase == .received) and
            progress.outbound_drained and progress.inbound_drained)
        {
            self.phase = if (self.phase == .pending) .sent else .ack_sent;
            self.rto_ms = progress.rto_ms;
            self.transmissions = 0;
            self.timeout_errors = 0;
            self.immediate = true;
        }
        if (self.phase != .sent and self.phase != .ack_sent) return null;
        if (!self.immediate and progress.now_ms < self.retry_at_ms) return null;
        if (self.sent_chunks == 65536) return self.fail(error.SctpShutdownBudgetExhausted);
        if (self.transmissions != 0 and !self.immediate) {
            if (self.timeout_errors == 10) return self.fail(error.SctpShutdownRetriesExhausted);
            self.timeout_errors += 1;
            self.rto_ms = @min(self.rto_ms * 2, 60000);
            self.retransmitted += 1;
        }
        self.transmissions += 1;
        self.sent_chunks += 1;
        self.retry_at_ms = progress.now_ms + self.rto_ms;
        self.immediate = false;
        if (self.phase == .ack_sent) return .{ .kind = 8, .value = "" };
        std.mem.writeInt(u32, output[0..4], progress.cumulative_tsn, .big);
        return .{ .kind = 7, .value = output[0..4] };
    }

    pub fn cancel(self: *Controller) void {
        self.stop(error.SctpCanceled);
    }

    fn advance(self: *Controller, now_ms: u64) !void {
        if (self.failure) |failure| return failure;
        if (now_ms < self.last_ms) return error.SctpClockWentBackwards;
        if (now_ms > std.math.maxInt(u64) - 3600000) return error.SctpClockOverflow;
        self.last_ms = now_ms;
        if (self.phase != .closed) {
            if (self.deadline_ms) |deadline| {
                if (now_ms >= deadline) return self.fail(error.SctpShutdownDeadline);
            }
        }
    }

    fn check_buffer(self: *const Controller, bytes: []const u8) !void {
        if (packet.overlap(bytes, std.mem.asBytes(self))) return error.SctpAliasedBuffer;
    }

    fn fail(self: *Controller, failure: anyerror) anyerror {
        self.stop(failure);
        return self.failure.?;
    }

    fn stop(self: *Controller, failure: anyerror) void {
        if (self.failure != null) return;
        self.failure = failure;
        self.phase = .closed;
        self.complete_pending = false;
        self.immediate = false;
    }
};

pub fn validate(chunk: packet.Input) !void {
    const expected: usize = switch (chunk.kind) {
        7 => 4,
        8, 14 => 0,
        else => return error.SctpUnexpectedChunk,
    };
    if (chunk.value.len != expected) return error.SctpInvalidLength;
}

fn check_rto(rto_ms: u32) !void {
    if (rto_ms < 1000 or rto_ms > 60000) return error.SctpInvalidTimeout;
}

const Fixture = struct {
    workspace: *send.Workspace,
    sender: send.Sender,
    controller: Controller,
    output: [1200]u8 = undefined,

    fn init() !Fixture {
        const workspace = try std.testing.allocator.create(send.Workspace);
        errdefer std.testing.allocator.destroy(workspace);
        return .{
            .workspace = workspace,
            .sender = try send.Sender.init(workspace, .{
                .initial_tsn = 100,
                .streams = 2,
                .receiver_window_bytes = 65536,
                .now_ms = 0,
            }),
            .controller = try Controller.init(.{ .now_ms = 0 }),
        };
    }

    fn deinit(self: *Fixture) void {
        self.sender.cancel();
        self.controller.cancel();
        std.testing.allocator.destroy(self.workspace);
    }

    fn poll(self: *Fixture, now_ms: u64) !?packet.Input {
        return self.controller.poll(.{
            .now_ms = now_ms,
            .cumulative_tsn = 99,
            .outbound_drained = self.sender.available(),
            .inbound_drained = true,
            .rto_ms = self.sender.rto_ms,
        }, &self.output);
    }

    fn receive(self: *Fixture, chunk: packet.Input, now_ms: u64) !Feed {
        return self.controller.receive(.{ .chunk = chunk, .now_ms = now_ms }, &self.sender);
    }
};

test "SCTP shutdown: graceful three-way exchange waits for outbound and application drains" {
    var first = try Fixture.init();
    defer first.deinit();
    var second = try Fixture.init();
    defer second.deinit();
    try first.sender.enqueue(.{ .bytes = "retained", .stream = 0, .ppid = 53 }, 0);
    try first.controller.request(0);
    try std.testing.expect(!first.controller.accepts_user_data());
    try std.testing.expectEqual(@as(?packet.Input, null), try first.poll(0));
    _ = (try first.sender.poll(0, &first.output)).?;
    _ = try first.sender.acknowledge_cumulative(.{ .cumulative_tsn = 100, .now_ms = 1 });
    const shutdown = (try first.poll(1)).?;
    try std.testing.expectEqual(@as(u8, 7), shutdown.kind);
    _ = try second.receive(shutdown, 1);
    try std.testing.expect(!second.controller.accepts_user_data());
    try std.testing.expectEqual(@as(?packet.Input, null), try second.controller.poll(.{
        .now_ms = 1,
        .cumulative_tsn = 100,
        .outbound_drained = true,
        .inbound_drained = false,
        .rto_ms = 1000,
    }, &second.output));
    const ack = (try second.poll(2)).?;
    try std.testing.expectEqual(@as(u8, 8), ack.kind);
    _ = try first.receive(ack, 2);
    const complete = (try first.poll(2)).?;
    try std.testing.expectEqual(@as(u8, 14), complete.kind);
    _ = try second.receive(complete, 2);
    try std.testing.expectEqual(Phase.closed, first.controller.phase);
    try std.testing.expectEqual(Phase.closed, second.controller.phase);
    try std.testing.expectEqual(@as(?packet.Input, null), try second.poll(5000));
}

test "SCTP shutdown: retransmits lost shutdown ack and complete with bounded T2 backoff" {
    var first = try Fixture.init();
    defer first.deinit();
    var second = try Fixture.init();
    defer second.deinit();
    try first.controller.request(0);
    _ = (try first.poll(0)).?;
    try std.testing.expectEqual(@as(?packet.Input, null), try first.poll(999));
    const retried = (try first.poll(1000)).?;
    try std.testing.expectEqual(@as(u32, 1), first.controller.retransmitted);
    try std.testing.expectEqual(@as(u32, 2000), first.controller.rto_ms);
    _ = try second.receive(retried, 1000);
    _ = (try second.poll(1000)).?;
    const ack = (try second.poll(2000)).?;
    _ = try first.receive(ack, 2000);
    _ = (try first.poll(2000)).?;
    const repeated_ack = (try second.poll(4000)).?;
    _ = try first.receive(repeated_ack, 4000);
    const repeated_complete = (try first.poll(4000)).?;
    try std.testing.expectEqual(@as(u8, 1), repeated_complete.flags);
    _ = try second.receive(repeated_complete, 4000);
    try std.testing.expectEqual(Phase.closed, second.controller.phase);
    try std.testing.expectEqual(@as(u32, 2), second.controller.retransmitted);
}

test "SCTP shutdown: simultaneous close sends ack on both sides and completes both" {
    var first = try Fixture.init();
    defer first.deinit();
    var second = try Fixture.init();
    defer second.deinit();
    try first.controller.request(0);
    try second.controller.request(0);
    const first_shutdown = (try first.poll(0)).?;
    const second_shutdown = (try second.poll(0)).?;
    _ = try first.receive(second_shutdown, 0);
    _ = try second.receive(first_shutdown, 0);
    const first_ack = (try first.poll(0)).?;
    const second_ack = (try second.poll(0)).?;
    try std.testing.expectEqual(@as(u8, 8), first_ack.kind);
    _ = try first.receive(second_ack, 0);
    _ = try second.receive(first_ack, 0);
    try std.testing.expectEqual(@as(u8, 14), (try first.poll(0)).?.kind);
    try std.testing.expectEqual(@as(u8, 14), (try second.poll(0)).?.kind);
}

test "SCTP shutdown: invalid cumulative and malformed chunks never commit closing state" {
    var fixture = try Fixture.init();
    defer fixture.deinit();
    var body: [4]u8 = undefined;
    std.mem.writeInt(u32, &body, 100, .big);
    try std.testing.expectError(error.SctpAckUnsent, fixture.receive(.{
        .kind = 7,
        .value = &body,
    }, 0));
    try std.testing.expectEqual(Phase.established, fixture.controller.phase);
    try std.testing.expect(fixture.controller.accepts_user_data());
    for (0..4) |length| {
        try std.testing.expectError(error.SctpInvalidLength, fixture.receive(.{
            .kind = 7,
            .value = body[0..length],
        }, 0));
    }
    try std.testing.expectError(error.SctpInvalidLength, fixture.receive(.{
        .kind = 8,
        .value = "bad",
    }, 0));
    _ = try fixture.receive(.{ .kind = 8, .value = "" }, 0);
    _ = try fixture.receive(.{ .kind = 14, .flags = 255, .value = "" }, 0);
    try std.testing.expectEqual(Phase.established, fixture.controller.phase);
    try std.testing.expectError(error.SctpUnexpectedChunk, validate(.{ .kind = 0, .value = "" }));
}

test "SCTP shutdown: peer data refreshes T2 and emits updated cumulative immediately" {
    var fixture = try Fixture.init();
    defer fixture.deinit();
    try fixture.controller.request(0);
    _ = (try fixture.poll(0)).?;
    _ = (try fixture.poll(1000)).?;
    try fixture.controller.peer_activity(.{ .now_ms = 1500, .rto_ms = 1000, .data = true });
    try std.testing.expectEqual(@as(u8, 0), fixture.controller.timeout_errors);
    const chunk = (try fixture.controller.poll(.{
        .now_ms = 1500,
        .cumulative_tsn = 123,
        .outbound_drained = true,
        .inbound_drained = true,
        .rto_ms = 1000,
    }, &fixture.output)).?;
    try std.testing.expectEqual(@as(u32, 123), std.mem.readInt(u32, chunk.value[0..4], .big));
    try std.testing.expectEqual(@as(?packet.Input, null), try fixture.poll(2499));
}

test "SCTP shutdown: deadlines retries cancellation aliases and clocks stay explicit" {
    var fixture = try Fixture.init();
    defer fixture.deinit();
    try std.testing.expectError(error.SctpInvalidTimeout, Controller.init(.{
        .now_ms = 0,
        .timeout_ms = 0,
    }));
    try std.testing.expectError(error.SctpClockOverflow, Controller.init(.{
        .now_ms = std.math.maxInt(u64),
    }));
    try fixture.controller.request(10);
    try std.testing.expectError(error.SctpClockWentBackwards, fixture.controller.request(9));
    try std.testing.expectError(error.BufferTooSmall, fixture.controller.poll(.{
        .now_ms = 10,
        .cumulative_tsn = 99,
        .outbound_drained = true,
        .inbound_drained = true,
        .rto_ms = 1000,
    }, fixture.output[0..3]));
    try std.testing.expectEqual(Phase.pending, fixture.controller.phase);
    _ = (try fixture.poll(10)).?;
    fixture.controller.timeout_errors = 10;
    try std.testing.expectError(error.SctpShutdownRetriesExhausted, fixture.poll(1010));
    fixture.controller.cancel();
    try std.testing.expectError(error.SctpShutdownRetriesExhausted, fixture.poll(1010));
    fixture.controller = try Controller.init(.{ .now_ms = 0, .timeout_ms = 100 });
    try fixture.controller.request(0);
    try std.testing.expectError(error.SctpShutdownDeadline, fixture.poll(100));
    fixture.controller = try Controller.init(.{ .now_ms = 0 });
    try std.testing.expectError(error.SctpAliasedBuffer, fixture.controller.receive(.{
        .chunk = .{ .kind = 7, .value = std.mem.asBytes(&fixture.controller)[0..4] },
        .now_ms = 0,
    }, &fixture.sender));
    fixture.controller.cancel();
    try std.testing.expectError(error.SctpCanceled, fixture.controller.request(0));
}

test "SCTP shutdown: malformed chunks clocks deadlines and closure state stay bounded fuzz" {
    try std.testing.fuzz({}, fuzz_shutdown, .{});
}

fn fuzz_shutdown(_: void, smith: *std.testing.Smith) !void {
    var fixture = try Fixture.init();
    defer fixture.deinit();
    var bytes: [8]u8 = undefined;
    var now_ms: u64 = 0;
    for (0..96) |_| {
        now_ms += smith.index(10001);
        switch (smith.index(5)) {
            0 => fixture.controller.request(now_ms) catch {},
            1 => _ = fixture.controller.poll(.{
                .now_ms = now_ms,
                .cumulative_tsn = smith.value(u32),
                .outbound_drained = smith.value(bool),
                .inbound_drained = smith.value(bool),
                .rto_ms = @intCast(smith.index(70001)),
            }, fixture.output[0..smith.index(9)]) catch {},
            2 => {
                for (&bytes) |*byte| byte.* = smith.value(u8);
                if (smith.value(bool)) std.mem.writeInt(u32, bytes[0..4], 99, .big);
                const kinds = [_]u8{ 7, 8, 14 };
                const kind = if (smith.value(bool)) kinds[smith.index(3)] else smith.value(u8);
                const length = if (smith.value(bool))
                    smith.index(9)
                else if (kind == 7) @as(usize, 4) else 0;
                _ = fixture.receive(.{
                    .kind = kind,
                    .flags = smith.value(u8),
                    .value = bytes[0..length],
                }, now_ms) catch {};
            },
            3 => fixture.controller.peer_activity(.{
                .now_ms = now_ms,
                .rto_ms = @intCast(smith.index(70001)),
                .data = smith.value(bool),
            }) catch {},
            else => if (smith.value(bool)) fixture.controller.cancel(),
        }
        try std.testing.expect(fixture.controller.sent_chunks <= 65536);
        try std.testing.expect(fixture.controller.received_chunks <= 65536);
        try std.testing.expect(fixture.controller.timeout_errors <= 10);
        if (fixture.controller.failure != null) {
            try std.testing.expectEqual(Phase.closed, fixture.controller.phase);
            try std.testing.expect(!fixture.controller.complete_pending);
            try std.testing.expect(!fixture.controller.accepts_user_data());
            break;
        }
    }
}

test "SCTP shutdown: total output and receive budgets stop duplicate storms" {
    var fixture = try Fixture.init();
    defer fixture.deinit();
    fixture.controller.received_chunks = 65536;
    try std.testing.expectError(error.SctpShutdownBudgetExhausted, fixture.receive(.{
        .kind = 8,
        .value = "",
    }, 0));
    fixture.controller = try Controller.init(.{ .now_ms = 0 });
    try fixture.controller.request(0);
    fixture.controller.sent_chunks = 65536;
    try std.testing.expectError(error.SctpShutdownBudgetExhausted, fixture.poll(0));
    fixture.controller = try Controller.init(.{ .now_ms = 0 });
    try fixture.controller.request(0);
    _ = (try fixture.poll(0)).?;
    _ = try fixture.receive(.{ .kind = 8, .value = "" }, 0);
    fixture.controller.sent_chunks = 65536;
    try std.testing.expectError(error.SctpShutdownBudgetExhausted, fixture.poll(0));
}
