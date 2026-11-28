const std = @import("std");
const packet = @import("packet.zig");

pub const streams_max = 32;
pub const bytes_max = 160;
pub const packets_max = 65536;
pub const Result = enum(u32) {
    nothing = 0,
    performed = 1,
    denied = 2,
    wrong_ssn = 3,
    busy = 4,
    bad_sequence = 5,
    in_progress = 6,
};
pub const Options = struct {
    local_initial_tsn: u32,
    remote_initial_tsn: u32,
    outbound_streams: u16,
    inbound_streams: u16,
    negotiated: bool,
    now_ms: u64,
    timeout_ms: u32 = 120000,
};
pub const Outgoing = struct {
    sequence: u32,
    response_sequence: u32,
    last_tsn: u32,
    streams_mask: u32,
};
pub const Response = struct { sequence: u32, result: Result, extended: bool = false };
pub const Input = struct { chunk: packet.Input, now_ms: u64 };
pub const Request = struct { streams_mask: u32, last_tsn: u32, now_ms: u64, rto_ms: u32 };
pub const Pending = struct { streams_mask: u32, last_tsn: u32, cache_index: u8, started_ms: u64 };
const Cache = struct {
    valid: bool = false,
    sequence: u32 = 0,
    digest: [32]u8 = @splat(0),
    kind: u16 = 0,
    result: Result = .denied,
};
const Flight = struct {
    outgoing: Outgoing,
    deadline_ms: u64,
    retry_at_ms: u64,
    rto_ms: u32,
    transmissions: u8 = 0,
    in_progress: bool = false,
};

pub const Controller = struct {
    options: Options,
    next_sequence: u32,
    peer_sequence: u32,
    last_ms: u64,
    cache: [2]Cache = @splat(.{}),
    cache_next: u8 = 0,
    replies: [2]Response = undefined,
    replies_count: u8 = 0,
    incoming: ?Pending = null,
    flight: ?Flight = null,
    outgoing_mask: u32 = 0,
    outgoing_denied: ?Result = null,
    received: u32 = 0,
    retransmitted: u32 = 0,
    timeout_errors: u8 = 0,
    failure: ?anyerror = null,

    pub fn init(options: Options) !Controller {
        if (options.inbound_streams == 0 or options.inbound_streams > streams_max or
            options.outbound_streams == 0 or options.outbound_streams > streams_max)
            return error.SctpInvalidStreamCount;
        if (options.timeout_ms == 0 or options.timeout_ms > 3600000)
            return error.SctpInvalidTimeout;
        if (options.now_ms > std.math.maxInt(u64) - 3600000) return error.SctpClockOverflow;
        return .{
            .options = options,
            .next_sequence = options.local_initial_tsn,
            .peer_sequence = options.remote_initial_tsn,
            .last_ms = options.now_ms,
        };
    }

    pub fn request(self: *Controller, value: Request) !void {
        try self.advance(value.now_ms);
        if (!self.options.negotiated) return error.SctpResetNotNegotiated;
        try check_mask(value.streams_mask, self.options.outbound_streams);
        if (value.rto_ms < 1000 or value.rto_ms > 60000) return error.SctpInvalidTimeout;
        if (self.flight != null or self.incoming != null or self.outgoing_mask != 0)
            return error.SctpResetBusy;
        if (self.outgoing_denied != null) return error.SctpResetDenied;
        self.flight = .{
            .outgoing = .{
                .sequence = self.next_sequence,
                .response_sequence = self.peer_sequence -% 1,
                .last_tsn = value.last_tsn,
                .streams_mask = value.streams_mask,
            },
            .deadline_ms = value.now_ms + self.options.timeout_ms,
            .retry_at_ms = value.now_ms,
            .rto_ms = value.rto_ms,
        };
        self.next_sequence +%= 1;
    }

    pub fn receive(self: *Controller, input: Input) !void {
        try self.advance(input.now_ms);
        if (!self.options.negotiated) return error.SctpResetNotNegotiated;
        try self.check_buffer(input.chunk.value);
        if (self.replies_count != 0) return error.SctpOutputBusy;
        var indices: [2]packet.Parameter = undefined;
        const parameters = try decode(input.chunk, &indices);
        for (parameters.items) |parameter| {
            try validate_parameter(parameter.kind, parameters.value(parameter), self.options);
        }
        if (self.received == packets_max) return self.fail(error.SctpResetBudgetExhausted);
        self.received += 1;
        for (parameters.items) |parameter| {
            const bytes = parameters.value(parameter);
            if (parameter.kind == 16) {
                try self.acknowledge(try decode_response(bytes), input.now_ms);
            } else try self.receive_request(parameter.kind, bytes, input.now_ms);
        }
    }

    pub fn incoming_ready(self: *const Controller, cumulative_tsn: u32) !?u32 {
        if (self.failure) |failure| return failure;
        const pending = self.incoming orelse return null;
        const distance = pending.last_tsn -% cumulative_tsn;
        if (distance == 0x80000000) return error.SctpAmbiguousTsn;
        if (distance != 0 and distance < 0x80000000) return null;
        return pending.streams_mask;
    }

    pub fn complete_incoming(self: *Controller, completion: struct {
        cumulative_tsn: u32,
        now_ms: u64,
    }) !void {
        try self.advance(completion.now_ms);
        const pending = self.incoming orelse return error.SctpNoPendingReset;
        if (try self.incoming_ready(completion.cumulative_tsn) == null) {
            return error.SctpResetPending;
        }
        const entry = &self.cache[pending.cache_index];
        try self.queue(.{ .sequence = entry.sequence, .result = .performed });
        entry.result = .performed;
        self.incoming = null;
    }

    pub fn confirm_outgoing(self: *Controller, mask: u32) !void {
        if (self.failure) |failure| return failure;
        if (mask == 0 or mask != self.outgoing_mask) return error.SctpWrongResetMask;
        self.outgoing_mask = 0;
    }

    pub fn poll(self: *Controller, now_ms: u64, output: []u8) !?packet.Input {
        try self.advance(now_ms);
        try self.check_buffer(output);
        if (self.replies_count != 0) {
            const result = try encode_responses(self.replies[0..self.replies_count], output);
            self.replies_count = 0;
            return result;
        }
        const flight = if (self.flight) |*value| value else return null;
        if (now_ms < flight.retry_at_ms) return null;
        const result = try encode_outgoing(flight.outgoing, self.options.outbound_streams, output);
        if (flight.transmissions == 32) return self.fail(error.SctpResetRetriesExhausted);
        if (flight.transmissions != 0) {
            if (!flight.in_progress) {
                if (self.timeout_errors == 10) return self.fail(error.SctpResetRetriesExhausted);
                self.timeout_errors += 1;
            }
            self.retransmitted += 1;
            flight.rto_ms = @min(flight.rto_ms * 2, 60000);
        }
        flight.transmissions += 1;
        flight.retry_at_ms = now_ms + flight.rto_ms;
        return result;
    }

    pub fn cancel(self: *Controller) void {
        self.stop(error.SctpCanceled);
    }

    fn receive_request(self: *Controller, kind: u16, bytes: []const u8, now_ms: u64) !void {
        const sequence = std.mem.readInt(u32, bytes[0..4], .big);
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
        for (self.cache) |entry| {
            if (!entry.valid or entry.sequence != sequence) continue;
            if (entry.kind != kind or !std.mem.eql(u8, &entry.digest, &digest))
                return error.SctpResetConflictingReplay;
            return self.queue(.{ .sequence = sequence, .result = entry.result });
        }
        if (sequence != self.peer_sequence)
            return self.queue(.{ .sequence = sequence, .result = .bad_sequence });
        const outgoing = if (kind == 13)
            try decode_outgoing(bytes, self.options.inbound_streams)
        else
            null;
        const index: u8 = if (self.incoming) |pending| pending.cache_index ^ 1 else self.cache_next;
        self.cache_next = index ^ 1;
        self.peer_sequence +%= 1;
        var result: Result = .denied;
        if (outgoing) |value| {
            if (self.incoming == null) {
                self.incoming = .{
                    .streams_mask = value.streams_mask,
                    .last_tsn = value.last_tsn,
                    .cache_index = index,
                    .started_ms = now_ms,
                };
                result = .in_progress;
            } else result = .busy;
        }
        self.cache[index] = .{
            .valid = true,
            .sequence = sequence,
            .digest = digest,
            .kind = kind,
            .result = result,
        };
        try self.queue(.{ .sequence = sequence, .result = result });
    }

    fn acknowledge(self: *Controller, response: Response, now_ms: u64) !void {
        const flight = if (self.flight) |*value| value else return;
        if (response.sequence != flight.outgoing.sequence) return;
        if (flight.transmissions == 0) return error.SctpResetAckUnsent;
        if (response.extended) return error.SctpResetUnexpectedTsn;
        if (response.result == .in_progress) {
            flight.in_progress = true;
            flight.retry_at_ms = now_ms + flight.rto_ms;
            return;
        }
        if (response.result == .nothing or response.result == .performed) {
            self.outgoing_mask = flight.outgoing.streams_mask;
        } else self.outgoing_denied = response.result;
        self.flight = null;
        self.timeout_errors = 0;
    }

    fn queue(self: *Controller, response: Response) !void {
        for (self.replies[0..self.replies_count]) |*current| {
            if (current.sequence == response.sequence) {
                current.* = response;
                return;
            }
        }
        if (self.replies_count == self.replies.len) return error.SctpOutputBusy;
        self.replies[self.replies_count] = response;
        self.replies_count += 1;
    }

    fn advance(self: *Controller, now_ms: u64) !void {
        if (self.failure) |failure| return failure;
        if (now_ms < self.last_ms) return error.SctpClockWentBackwards;
        if (now_ms > std.math.maxInt(u64) - 3600000) return error.SctpClockOverflow;
        self.last_ms = now_ms;
        if (self.flight) |flight| {
            if (now_ms >= flight.deadline_ms) return self.fail(error.SctpResetDeadline);
        }
        if (self.incoming) |pending| {
            if (now_ms - pending.started_ms >= self.options.timeout_ms)
                return self.fail(error.SctpResetDeadline);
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
        self.incoming = null;
        self.flight = null;
        self.replies_count = 0;
        self.outgoing_mask = 0;
        self.cache = @splat(.{});
    }
};

pub fn stream_mask(count: u16) !u32 {
    if (count == 0 or count > streams_max) return error.SctpInvalidStreamCount;
    return @intCast((@as(u64, 1) << @intCast(count)) - 1);
}

pub fn check_mask(mask: u32, streams: u16) !void {
    const valid = try stream_mask(streams);
    if (mask == 0 or mask & ~valid != 0) return error.SctpWrongResetMask;
}

pub fn decode(input: packet.Input, indices: []packet.Parameter) !packet.Parameters {
    if (input.kind != 130) return error.SctpUnexpectedChunk;
    if (input.value.len > bytes_max) return error.SctpResetTooLarge;
    const parsed = try packet.parse_parameters(input.value, indices[0..@min(2, indices.len)]);
    if (parsed.items.len == 0) return error.SctpResetEmpty;
    for (parsed.items) |parameter| {
        if (parameter.kind < 13 or parameter.kind > 18) return error.SctpResetUnknownParameter;
    }
    if (parsed.items.len == 2) {
        const first = parsed.items[0].kind;
        const second = parsed.items[1].kind;
        if (!((first == 13 and second == 14) or (first == 17 and second == 18) or
            (first == 16 and (second == 13 or second == 16))))
            return error.SctpResetInvalidCombination;
    }
    return parsed;
}

pub fn decode_outgoing(bytes: []const u8, streams: u16) !Outgoing {
    if (bytes.len < 12) return error.SctpTruncated;
    return .{
        .sequence = std.mem.readInt(u32, bytes[0..4], .big),
        .response_sequence = std.mem.readInt(u32, bytes[4..8], .big),
        .last_tsn = std.mem.readInt(u32, bytes[8..12], .big),
        .streams_mask = try decode_streams(bytes[12..], streams),
    };
}

pub fn decode_response(bytes: []const u8) !Response {
    if (bytes.len != 8 and bytes.len != 16) return error.SctpInvalidLength;
    const result = std.enums.fromInt(Result, std.mem.readInt(u32, bytes[4..8], .big)) orelse
        return error.SctpResetInvalidResult;
    return .{
        .sequence = std.mem.readInt(u32, bytes[0..4], .big),
        .result = result,
        .extended = bytes.len == 16,
    };
}

pub fn encode_outgoing(value: Outgoing, streams: u16, output: []u8) !packet.Input {
    try check_mask(value.streams_mask, streams);
    var bytes: [76]u8 = undefined;
    std.mem.writeInt(u32, bytes[0..4], value.sequence, .big);
    std.mem.writeInt(u32, bytes[4..8], value.response_sequence, .big);
    std.mem.writeInt(u32, bytes[8..12], value.last_tsn, .big);
    var length: usize = 12;
    if (value.streams_mask != try stream_mask(streams)) {
        for (0..streams_max) |index| {
            if (value.streams_mask & (@as(u32, 1) << @intCast(index)) == 0) continue;
            std.mem.writeInt(u16, bytes[length..][0..2], @intCast(index), .big);
            length += 2;
        }
    }
    const parameter: packet.ParameterInput = .{ .kind = 13, .value = bytes[0..length] };
    return .{
        .kind = 130,
        .value = try packet.encode_parameters(&.{parameter}, output),
    };
}

pub fn encode_responses(values: []const Response, output: []u8) !packet.Input {
    if (values.len == 0 or values.len > 2) return error.SctpResetInvalidCombination;
    var bodies: [2][8]u8 = undefined;
    var parameters: [2]packet.ParameterInput = undefined;
    for (values, 0..) |value, index| {
        if (value.extended) return error.SctpResetUnexpectedTsn;
        std.mem.writeInt(u32, bodies[index][0..4], value.sequence, .big);
        std.mem.writeInt(u32, bodies[index][4..8], @backingInt(value.result), .big);
        parameters[index] = .{ .kind = 16, .value = &bodies[index] };
    }
    return .{
        .kind = 130,
        .value = try packet.encode_parameters(parameters[0..values.len], output),
    };
}

fn decode_streams(bytes: []const u8, streams: u16) !u32 {
    const all = try stream_mask(streams);
    if (bytes.len == 0) return all;
    if (bytes.len % 2 != 0 or bytes.len > streams_max * 2) return error.SctpInvalidLength;
    var mask: u32 = 0;
    for (0..bytes.len / 2) |index| {
        const stream = std.mem.readInt(u16, bytes[index * 2 ..][0..2], .big);
        if (stream >= streams) return error.SctpInvalidStream;
        const bit = @as(u32, 1) << @intCast(stream);
        if (mask & bit != 0) return error.SctpResetDuplicateStream;
        mask |= bit;
    }
    return mask;
}

fn validate_parameter(kind: u16, bytes: []const u8, options: Options) !void {
    switch (kind) {
        13 => _ = try decode_outgoing(bytes, options.inbound_streams),
        14 => {
            if (bytes.len < 4) return error.SctpTruncated;
            _ = try decode_streams(bytes[4..], options.outbound_streams);
        },
        15 => if (bytes.len != 4) return error.SctpInvalidLength,
        16 => _ = try decode_response(bytes),
        17, 18 => if (bytes.len != 8) return error.SctpInvalidLength,
        else => return error.SctpResetUnknownParameter,
    }
}

const test_options: Options = .{
    .local_initial_tsn = 100,
    .remote_initial_tsn = 200,
    .outbound_streams = 4,
    .inbound_streams = 4,
    .negotiated = true,
    .now_ms = 0,
};
const test_outgoing: Outgoing = .{
    .sequence = 200,
    .response_sequence = 99,
    .last_tsn = 9,
    .streams_mask = 2,
};

fn response_at(controller: *Controller, now_ms: u64, output: []u8) !Response {
    const chunk = (try controller.poll(now_ms, output)).?;
    var indices: [2]packet.Parameter = undefined;
    const parsed = try decode(chunk, &indices);
    try std.testing.expectEqual(@as(usize, 1), parsed.items.len);
    try std.testing.expectEqual(@as(u16, 16), parsed.items[0].kind);
    return decode_response(parsed.value(parsed.items[0]));
}

test "SCTP reset: independent Python parameters have exact bytes and bounded borrowed views" {
    var output: [bytes_max]u8 = undefined;
    const encoded = try encode_outgoing(.{
        .sequence = 0x01020304,
        .response_sequence = 0xfefdfcfb,
        .last_tsn = 0xffffffff,
        .streams_mask = 2,
    }, 4, &output);
    const reference = @embedFile("testing/reconfig-outgoing.bin");
    try std.testing.expectEqualSlices(u8, reference, encoded.value);
    var indices: [2]packet.Parameter = undefined;
    const parsed = try decode(encoded, &indices);
    const outgoing = try decode_outgoing(parsed.value(parsed.items[0]), 4);
    try std.testing.expectEqual(@as(u32, 2), outgoing.streams_mask);
    const responses = try encode_responses(&.{
        .{ .sequence = 0x01020304, .result = .performed },
        .{ .sequence = 0x01020305, .result = .in_progress },
    }, &output);
    try std.testing.expectEqualSlices(
        u8,
        @embedFile("testing/reconfig-responses.bin"),
        responses.value,
    );
    try std.testing.expectEqual(std.math.maxInt(u32), try stream_mask(32));
    try std.testing.expectError(error.SctpWrongResetMask, check_mask(0, 32));
    try std.testing.expectError(error.SctpWrongResetMask, check_mask(16, 4));
}

test "SCTP reset: incoming barrier replay and conflicting request contents remain explicit" {
    var controller = try Controller.init(test_options);
    var input: [bytes_max]u8 = undefined;
    var output: [bytes_max]u8 = undefined;
    const chunk = try encode_outgoing(test_outgoing, 4, &input);
    try controller.receive(.{ .chunk = chunk, .now_ms = 0 });
    try std.testing.expect((try controller.incoming_ready(8)) == null);
    try std.testing.expectError(error.SctpResetPending, controller.complete_incoming(.{
        .cumulative_tsn = 8,
        .now_ms = 0,
    }));
    try std.testing.expectEqual(
        Result.in_progress,
        (try response_at(&controller, 0, &output)).result,
    );
    try std.testing.expectEqual(@as(?u32, 2), try controller.incoming_ready(9));
    try controller.complete_incoming(.{ .cumulative_tsn = 9, .now_ms = controller.last_ms });
    try std.testing.expectEqual(
        Result.performed,
        (try response_at(&controller, 1, &output)).result,
    );
    try controller.receive(.{ .chunk = chunk, .now_ms = 2 });
    try std.testing.expect(controller.incoming == null);
    try std.testing.expectEqual(
        Result.performed,
        (try response_at(&controller, 2, &output)).result,
    );
    var other = test_outgoing;
    other.last_tsn = 10;
    try std.testing.expectError(error.SctpResetConflictingReplay, controller.receive(.{
        .chunk = try encode_outgoing(other, 4, &input),
        .now_ms = 3,
    }));
    try std.testing.expectEqual(@as(u32, 201), controller.peer_sequence);
}

test "SCTP reset: outgoing loss backs off and actual response authorizes one SSN reset" {
    var controller = try Controller.init(test_options);
    var output: [bytes_max]u8 = undefined;
    var input: [bytes_max]u8 = undefined;
    try controller.request(.{ .streams_mask = 2, .last_tsn = 109, .now_ms = 0, .rto_ms = 1000 });
    _ = (try controller.poll(0, &output)).?;
    try std.testing.expect((try controller.poll(999, &output)) == null);
    _ = (try controller.poll(1000, &output)).?;
    try std.testing.expectEqual(@as(u32, 1), controller.retransmitted);
    try std.testing.expectEqual(@as(u32, 2000), controller.flight.?.rto_ms);
    try std.testing.expectError(error.SctpResetBusy, controller.request(.{
        .streams_mask = 1,
        .last_tsn = 109,
        .now_ms = 1000,
        .rto_ms = 1000,
    }));
    try controller.receive(.{
        .chunk = try encode_responses(&.{.{ .sequence = 100, .result = .performed }}, &input),
        .now_ms = 1010,
    });
    try std.testing.expectEqual(@as(u32, 2), controller.outgoing_mask);
    try std.testing.expect(controller.flight == null);
    try std.testing.expectError(error.SctpWrongResetMask, controller.confirm_outgoing(1));
    try controller.confirm_outgoing(2);
    try controller.request(.{
        .streams_mask = 2,
        .last_tsn = 109,
        .now_ms = 1010,
        .rto_ms = 1000,
    });
    try std.testing.expectEqual(@as(u32, 101), controller.flight.?.outgoing.sequence);
}

test "SCTP reset: progress suppresses timeout errors while absolute deadline stays bounded" {
    var options = test_options;
    options.timeout_ms = 10000;
    var controller = try Controller.init(options);
    var output: [bytes_max]u8 = undefined;
    var input: [bytes_max]u8 = undefined;
    try controller.request(.{ .streams_mask = 1, .last_tsn = 100, .now_ms = 0, .rto_ms = 1000 });
    _ = (try controller.poll(0, &output)).?;
    try controller.receive(.{
        .chunk = try encode_responses(&.{.{ .sequence = 100, .result = .in_progress }}, &input),
        .now_ms = 100,
    });
    _ = (try controller.poll(1100, &output)).?;
    try std.testing.expectEqual(@as(u8, 0), controller.timeout_errors);
    try std.testing.expectEqual(@as(u32, 1), controller.retransmitted);
    try std.testing.expectError(error.SctpResetDeadline, controller.poll(10000, &output));
    try std.testing.expect(controller.flight == null);
    controller.cancel();
    try std.testing.expectError(error.SctpResetDeadline, controller.poll(10001, &output));
}

test "SCTP reset: negotiation sequence order and responses to unsent requests reject" {
    var controller = try Controller.init(test_options);
    var input: [bytes_max]u8 = undefined;
    var output: [bytes_max]u8 = undefined;
    var outgoing = test_outgoing;
    outgoing.sequence += 1;
    try controller.receive(.{
        .chunk = try encode_outgoing(outgoing, 4, &input),
        .now_ms = 0,
    });
    try std.testing.expectEqual(
        Result.bad_sequence,
        (try response_at(&controller, 0, &output)).result,
    );
    try std.testing.expectEqual(@as(u32, 200), controller.peer_sequence);
    try controller.request(.{ .streams_mask = 1, .last_tsn = 100, .now_ms = 0, .rto_ms = 1000 });
    outgoing.sequence = 200;
    outgoing.response_sequence = 100;
    try std.testing.expectError(error.SctpResetAckUnsent, controller.receive(.{
        .chunk = try encode_responses(&.{.{ .sequence = 100, .result = .performed }}, &input),
        .now_ms = 0,
    }));
    try std.testing.expectEqual(@as(u32, 200), controller.peer_sequence);
    controller.options.negotiated = false;
    try std.testing.expectError(error.SctpResetNotNegotiated, controller.receive(.{
        .chunk = try encode_outgoing(outgoing, 4, &input),
        .now_ms = 0,
    }));
}

test "SCTP reset: unsupported stream growth is denied without growing storage" {
    var controller = try Controller.init(test_options);
    var body: [8]u8 = .{ 0, 0, 0, 200, 0, 8, 0, 0 };
    var input: [bytes_max]u8 = undefined;
    var output: [bytes_max]u8 = undefined;
    const bytes = try packet.encode_parameters(&.{.{ .kind = 17, .value = &body }}, &input);
    try controller.receive(.{ .chunk = .{ .kind = 130, .value = bytes }, .now_ms = 0 });
    try std.testing.expectEqual(Result.denied, (try response_at(&controller, 0, &output)).result);
    try std.testing.expect(controller.incoming == null);
    try std.testing.expectEqual(@as(u16, 4), controller.options.outbound_streams);
}

test "SCTP reset: truncation illegal combinations and aliases reject before output mutation" {
    const bytes = @embedFile("testing/reconfig-outgoing.bin");
    var indices: [2]packet.Parameter = undefined;
    for (0..bytes.len) |length| {
        const value = decode(.{ .kind = 130, .value = bytes[0..length] }, &indices);
        if (length == 18) {
            _ = try value;
        } else if (value) |_| return error.TestUnexpectedResult else |_| {}
    }
    var body: [bytes_max]u8 = undefined;
    const encoded = try packet.encode_parameters(&.{
        .{ .kind = 13, .value = bytes[4..18] },
        .{ .kind = 13, .value = bytes[4..18] },
    }, &body);
    try std.testing.expectError(error.SctpResetInvalidCombination, decode(.{
        .kind = 130,
        .value = encoded,
    }, &indices));
    var controller = try Controller.init(test_options);
    try controller.request(.{ .streams_mask = 1, .last_tsn = 100, .now_ms = 0, .rto_ms = 1000 });
    try std.testing.expectError(error.BufferTooSmall, controller.poll(0, body[0..1]));
    try std.testing.expectEqual(@as(u8, 0), controller.flight.?.transmissions);
    try std.testing.expectError(error.SctpAliasedBuffer, controller.poll(
        0,
        std.mem.asBytes(&controller),
    ));
    _ = try controller.poll(1, &body);
    try std.testing.expectError(error.SctpClockWentBackwards, controller.poll(0, &body));
}

test "SCTP reset: lifetime budget cancellation and sequence wrap stay explicit" {
    var options = test_options;
    options.remote_initial_tsn = 0xffffffff;
    var controller = try Controller.init(options);
    var input: [bytes_max]u8 = undefined;
    var output: [bytes_max]u8 = undefined;
    var outgoing = test_outgoing;
    outgoing.sequence = 0xffffffff;
    for (0..2) |_| {
        try controller.receive(.{
            .chunk = try encode_outgoing(outgoing, 4, &input),
            .now_ms = 0,
        });
        try controller.complete_incoming(.{ .cumulative_tsn = 9, .now_ms = controller.last_ms });
        _ = try controller.poll(0, &output);
        outgoing.sequence +%= 1;
    }
    try std.testing.expectEqual(@as(u32, 1), controller.peer_sequence);
    controller.received = packets_max;
    try std.testing.expectError(error.SctpResetBudgetExhausted, controller.receive(.{
        .chunk = try encode_outgoing(outgoing, 4, &input),
        .now_ms = 0,
    }));
    controller.cancel();
    try std.testing.expectError(error.SctpResetBudgetExhausted, controller.poll(0, &output));
    try std.testing.expect(controller.incoming == null);
}

test "SCTP reset: hostile packets retries clock and progress keep bounded state fuzz" {
    try std.testing.fuzz({}, fuzz_reset, .{});
}

fn fuzz_reset(_: void, smith: *std.testing.Smith) !void {
    var options = test_options;
    options.local_initial_tsn = smith.value(u32);
    options.remote_initial_tsn = smith.value(u32);
    var controller = try Controller.init(options);
    var input: [bytes_max + 1]u8 = undefined;
    var output: [bytes_max]u8 = undefined;
    var now: u64 = 0;
    for (0..64) |_| {
        now += smith.index(3001);
        switch (smith.index(5)) {
            0 => controller.request(.{
                .streams_mask = 1 + @as(u32, @intCast(smith.index(15))),
                .last_tsn = smith.value(u32),
                .now_ms = now,
                .rto_ms = 1000,
            }) catch {},
            1 => try fuzz_receive(&controller, smith, &input, now),
            2 => {
                const length = smith.index(output.len + 1);
                const chunk = controller.poll(now, output[0..length]) catch null;
                if (chunk) |value| {
                    var indices: [2]packet.Parameter = undefined;
                    _ = try decode(value, &indices);
                }
            },
            3 => {
                if (controller.incoming) |pending| {
                    controller.complete_incoming(.{
                        .cumulative_tsn = pending.last_tsn,
                        .now_ms = now,
                    }) catch {};
                }
            },
            4 => if (controller.outgoing_mask != 0) {
                try controller.confirm_outgoing(controller.outgoing_mask);
            },
            else => return error.TestUnexpectedResult,
        }
        try check_controller(&controller);
        if (controller.failure != null) break;
    }
    controller.cancel();
    try check_controller(&controller);
}

fn fuzz_receive(
    controller: *Controller,
    smith: *std.testing.Smith,
    output: []u8,
    now: u64,
) !void {
    var chunk: packet.Input = undefined;
    switch (smith.index(3)) {
        0 => {
            const length = smith.index(output.len + 1);
            for (output[0..length]) |*byte| byte.* = smith.value(u8);
            chunk = .{ .kind = 130, .value = output[0..length] };
        },
        1 => chunk = try encode_outgoing(.{
            .sequence = controller.peer_sequence +% @as(u32, @intCast(smith.index(3))),
            .response_sequence = controller.next_sequence -% 1,
            .last_tsn = smith.value(u32),
            .streams_mask = 1 + @as(u32, @intCast(smith.index(15))),
        }, 4, output),
        2 => {
            const result = std.enums.fromInt(Result, @as(u32, @intCast(smith.index(7)))).?;
            chunk = try encode_responses(&.{.{
                .sequence = controller.next_sequence -% 1,
                .result = result,
            }}, output);
        },
        else => return error.TestUnexpectedResult,
    }
    controller.receive(.{ .chunk = chunk, .now_ms = now }) catch {};
}

fn check_controller(controller: *const Controller) !void {
    try std.testing.expect(controller.replies_count <= 2);
    try std.testing.expect(controller.received <= packets_max);
    if (controller.incoming) |pending| {
        try check_mask(pending.streams_mask, controller.options.inbound_streams);
        try std.testing.expect(controller.cache[pending.cache_index].valid);
        try std.testing.expectEqual(
            Result.in_progress,
            controller.cache[pending.cache_index].result,
        );
    }
    if (controller.flight) |flight| {
        try check_mask(flight.outgoing.streams_mask, controller.options.outbound_streams);
        try std.testing.expect(flight.transmissions <= 32);
        try std.testing.expect(flight.rto_ms >= 1000 and flight.rto_ms <= 60000);
        try std.testing.expectEqual(@as(u32, 0), controller.outgoing_mask);
    }
    if (controller.failure != null) {
        try std.testing.expect(controller.incoming == null and controller.flight == null);
        try std.testing.expectEqual(@as(u8, 0), controller.replies_count);
    }
}

test "SCTP reset: late incoming completion cannot bypass the absolute deadline" {
    var options = test_options;
    options.timeout_ms = 10000;
    var controller = try Controller.init(options);
    var input: [bytes_max]u8 = undefined;
    var output: [bytes_max]u8 = undefined;
    try controller.receive(.{
        .chunk = try encode_outgoing(test_outgoing, 4, &input),
        .now_ms = 0,
    });
    _ = try controller.poll(0, &output);
    try std.testing.expectError(error.SctpResetDeadline, controller.complete_incoming(.{
        .cumulative_tsn = test_outgoing.last_tsn,
        .now_ms = 10000,
    }));
    try std.testing.expect(controller.incoming == null);
    try std.testing.expectError(error.SctpResetDeadline, controller.poll(10000, &output));
}

test "SCTP reset: peer request never invents successful result for a local outgoing reset" {
    var controller = try Controller.init(test_options);
    var input: [bytes_max]u8 = undefined;
    var output: [bytes_max]u8 = undefined;
    try controller.request(.{ .streams_mask = 1, .last_tsn = 100, .now_ms = 0, .rto_ms = 1000 });
    _ = try controller.poll(0, &output);
    var outgoing = test_outgoing;
    outgoing.response_sequence = 100;
    try controller.receive(.{
        .chunk = try encode_outgoing(outgoing, 4, &input),
        .now_ms = 10,
    });
    try std.testing.expect(controller.flight != null);
    try std.testing.expectEqual(@as(u32, 0), controller.outgoing_mask);
    try std.testing.expect(controller.incoming != null);
    _ = try controller.poll(10, &output);
    try controller.receive(.{
        .chunk = try encode_responses(&.{.{ .sequence = 100, .result = .denied }}, &input),
        .now_ms = 11,
    });
    try std.testing.expectEqual(@as(?Result, .denied), controller.outgoing_denied);
    try std.testing.expectEqual(@as(u32, 0), controller.outgoing_mask);
}
