const std = @import("std");
const packet = @import("packet.zig");
const chunks = @import("chunks.zig");
const cookie = @import("cookie.zig");
const parameters = @import("parameters.zig");

pub const datagram_bytes_max = 1200;
pub const streams_max = 32;
pub const transmissions_max = 8;
pub const packets_max = 8192;
pub const Role = enum { initiator, responder };
pub const Phase = enum { listening, cookie_wait, cookie_echoed, established, closed };
pub const Options = struct {
    authentication: cookie.Authentication,
    local_port: u16,
    remote_port: u16,
    local_tag: u32,
    initial_tsn: u32,
    now_ms: u64,
    role: Role = .responder,
    outbound_streams: u16 = 16,
    inbound_streams: u16 = 16,
    receiver_window_bytes: u32 = 4096,
    cookie_lifetime_ms: u32 = 30000,
    timeout_ms: u32 = 18000,
    rto_ms: u32 = 3000,
    mtu_bytes: u16 = 1160,
    reconfiguration: bool = false,
};
pub const Input = struct { bytes: []const u8, now_ms: u64 };
pub const Feed = struct { established_now: bool = false, remaining: ?packet.Message = null };

pub const Handshake = struct {
    options: Options,
    phase: Phase,
    negotiated: ?cookie.State = null,
    failure: ?anyerror = null,
    deadline_ms: u64,
    last_ms: u64,
    retry_at_ms: u64,
    rto_ms: u32,
    transmissions: u8 = 0,
    stale_restarts: u8 = 0,
    received: u32 = 0,
    reply_len: u16 = 0,
    flight_len: u16 = 0,
    reply: [datagram_bytes_max]u8 = undefined,
    flight: [datagram_bytes_max]u8 = undefined,

    pub fn init(options: Options) !Handshake {
        try validate_options(options);
        var result: Handshake = .{
            .options = options,
            .phase = if (options.role == .initiator) .cookie_wait else .listening,
            .deadline_ms = options.now_ms + options.timeout_ms,
            .last_ms = options.now_ms,
            .retry_at_ms = options.now_ms,
            .rto_ms = options.rto_ms,
        };
        if (options.role == .initiator) try result.make_initial_flight();
        return result;
    }

    pub fn poll(self: *Handshake, now_ms: u64, output: []u8) !?[]const u8 {
        try self.advance(now_ms);
        try self.check_buffer(output);
        if (self.reply_len != 0) {
            const bytes = try copy(self.reply[0..self.reply_len], output);
            self.reply_len = 0;
            return bytes;
        }
        if (self.flight_len == 0 or now_ms < self.retry_at_ms) return null;
        if (self.transmissions == transmissions_max) return self.fail(error.SctpRetriesExhausted);
        const bytes = try copy(self.flight[0..self.flight_len], output);
        self.retry_at_ms = now_ms + self.rto_ms;
        self.rto_ms = @min(self.rto_ms * 2, 60000);
        self.transmissions += 1;
        return bytes;
    }

    pub fn receive(self: *Handshake, input: Input, indices: []packet.Chunk) !Feed {
        try self.advance(input.now_ms);
        try self.check_buffer(input.bytes);
        try self.check_buffer(std.mem.sliceAsBytes(indices));
        if (self.phase != .established) {
            if (self.received == packets_max) return self.fail(error.SctpPacketsExhausted);
            self.received += 1;
        }
        if (self.reply_len != 0) return error.SctpOutputBusy;
        if (input.bytes.len > packet.packet_bytes_max) return error.SctpPacketTooLarge;
        const message = try packet.parse(input.bytes, indices);
        if (message.header.source_port != self.options.remote_port or
            message.header.destination_port != self.options.local_port) return error.SctpWrongPort;
        try validate_bundle(message);
        for (message.chunks) |chunk| {
            if (chunk.kind == 6) return self.receive_abort(message, message.value(chunk));
        }
        const first = message.value(message.chunks[0]);
        if (first.kind == 1) {
            if (message.header.verification_tag != 0) return error.SctpWrongVerificationTag;
            try self.receive_initial(first, input.now_ms);
            return .{};
        }
        const reflected = first.kind == 14 and first.flags & 1 != 0;
        const expected_tag = if (reflected)
            (self.negotiated orelse return error.SctpNotEstablished).remote_tag
        else
            self.options.local_tag;
        if (message.header.verification_tag != expected_tag)
            return error.SctpWrongVerificationTag;
        switch (first.kind) {
            2 => {
                try self.receive_initial_ack(first, input.now_ms);
                return .{};
            },
            10 => return self.receive_cookie_echo(message, first.value, input.now_ms),
            11 => return self.receive_cookie_ack(message, first),
            9 => return self.receive_error(message, first, input.now_ms),
            else => {
                if (self.phase != .established) return error.SctpNotEstablished;
                return .{ .remaining = message };
            },
        }
    }

    pub fn tick(self: *Handshake, now_ms: u64) !void {
        try self.advance(now_ms);
    }

    pub fn abort(self: *Handshake, now_ms: u64, output: []u8) ![]const u8 {
        try self.advance(now_ms);
        try self.check_buffer(output);
        const state = self.negotiated orelse return error.SctpNotEstablished;
        const bytes = try self.encode(state.remote_tag, &.{.{ .kind = 6, .value = "" }}, output);
        self.stop(null);
        return bytes;
    }

    pub fn cancel(self: *Handshake) void {
        self.stop(error.SctpCanceled);
    }

    pub fn finish(self: *Handshake) !void {
        if (self.phase != .established) return error.SctpNotEstablished;
        self.stop(null);
    }

    pub fn abort_with_reason(self: *Handshake, options: struct {
        now_ms: u64,
        reason: []const u8,
    }, output: []u8) ![]const u8 {
        try self.advance(options.now_ms);
        try self.check_buffer(options.reason);
        try self.check_buffer(output);
        if (options.reason.len > 64) return error.SctpAbortReasonTooLarge;
        const state = self.negotiated orelse return error.SctpNotEstablished;
        var cause: [68]u8 = @splat(0);
        const length = 4 + options.reason.len;
        std.mem.writeInt(u16, cause[0..2], 12, .big);
        std.mem.writeInt(u16, cause[2..4], @intCast(length), .big);
        @memcpy(cause[4..length], options.reason);
        const bytes = try self.encode(state.remote_tag, &.{.{
            .kind = 6,
            .value = cause[0 .. (length + 3) & ~@as(usize, 3)],
        }}, output);
        self.stop(null);
        return bytes;
    }

    fn receive_initial(self: *Handshake, input: packet.Input, now_ms: u64) !void {
        const initial = try fixed_initial(input);
        if (self.negotiated) |state| {
            if (initial.initiate_tag != state.remote_tag or initial.initial_tsn != state.remote_tsn)
                return error.SctpRestartUnsupported;
        }
        const parsed = try parameters.parse(input.value[16..], .{ .acknowledgement = false });
        const state = self.negotiate(initial, .{
            .now_ms = now_ms,
            .reconfiguration = parsed.reconfiguration,
        });
        var cookie_bytes: [cookie.encoded_bytes]u8 = undefined;
        const sealed = try cookie.seal(state, self.options.authentication, &cookie_bytes);
        var inputs: [parameters.reports_max + 2]packet.ParameterInput = undefined;
        inputs[0] = .{ .kind = 7, .value = sealed };
        for (parsed.reports[0..parsed.reports_count], 0..) |range, index|
            inputs[index + 1] = .{ .kind = 8, .value = parsed.value(range) };
        var count: usize = parsed.reports_count + 1;
        if (self.options.reconfiguration) {
            inputs[count] = reconfiguration_parameter;
            count += 1;
        }
        var body: [datagram_bytes_max]u8 = undefined;
        const chunk = try chunks.encode_init(self.initial_options(.{
            .parameters = inputs[0..count],
            .acknowledgement = true,
        }), &body);
        const encoded = try self.encode(state.remote_tag, &.{chunk}, &self.reply);
        self.reply_len = @intCast(encoded.len);
    }

    fn receive_initial_ack(self: *Handshake, input: packet.Input, now_ms: u64) !void {
        if (self.phase == .cookie_echoed or self.phase == .established) return;
        if (self.phase != .cookie_wait) return error.SctpUnexpectedChunk;
        const initial = try fixed_initial(input);
        const parsed = try parameters.parse(input.value[16..], .{ .acknowledgement = true });
        const range = parsed.cookie orelse return error.SctpMissingCookie;
        var outgoing: [2]packet.Input = undefined;
        outgoing[0] = .{ .kind = 10, .value = parsed.value(range) };
        var cause_bytes: [datagram_bytes_max]u8 = undefined;
        const count: usize = if (parsed.reports_count == 0) 1 else 2;
        if (count == 2) outgoing[1] = .{
            .kind = 9,
            .value = try unrecognized_cause(parsed, &cause_bytes),
        };
        var encoded: [datagram_bytes_max]u8 = undefined;
        const bytes = try self.encode(initial.initiate_tag, outgoing[0..count], &encoded);
        @memcpy(self.flight[0..bytes.len], bytes);
        self.flight_len = @intCast(bytes.len);
        self.negotiated = self.negotiate(initial, .{
            .now_ms = now_ms,
            .reconfiguration = parsed.reconfiguration,
        });
        self.phase = .cookie_echoed;
        self.transmissions = 0;
        self.rto_ms = self.options.rto_ms;
        self.retry_at_ms = now_ms;
    }

    fn receive_cookie_echo(
        self: *Handshake,
        message: packet.Message,
        bytes: []const u8,
        now_ms: u64,
    ) !Feed {
        const state = try cookie.authenticate(bytes, self.options.authentication);
        if (state.local_port != self.options.local_port or
            state.remote_port != self.options.remote_port or
            state.local_tag != self.options.local_tag or
            state.local_tsn != self.options.initial_tsn or
            state.local_window_bytes != self.options.receiver_window_bytes or
            state.outbound_streams > self.options.outbound_streams or
            state.inbound_streams > self.options.inbound_streams or
            (state.reconfiguration and !self.options.reconfiguration))
            return error.SctpCookieWrongEndpoint;
        if (self.negotiated) |current| {
            if (!same_association(current, state)) return error.SctpRestartUnsupported;
        }
        if (self.phase != .established) {
            cookie.validate_time(state, now_ms) catch |err| {
                if (err != error.SctpStaleCookie) return err;
                try self.queue_stale_cookie(state, now_ms);
                return .{};
            };
        }
        const encoded = try self.encode(
            state.remote_tag,
            &.{.{ .kind = 11, .value = "" }},
            &self.reply,
        );
        self.reply_len = @intCast(encoded.len);
        const fresh = self.phase != .established;
        if (self.negotiated == null) self.negotiated = state;
        self.phase = .established;
        self.clear_flight();
        return .{ .established_now = fresh, .remaining = remainder(message) };
    }

    fn receive_cookie_ack(self: *Handshake, message: packet.Message, first: packet.Input) !Feed {
        if (first.value.len != 0) return error.SctpInvalidLength;
        if (self.phase != .cookie_echoed and self.phase != .established)
            return error.SctpUnexpectedChunk;
        const fresh = self.phase != .established;
        self.phase = .established;
        self.clear_flight();
        return .{ .established_now = fresh, .remaining = remainder(message) };
    }

    fn receive_error(
        self: *Handshake,
        message: packet.Message,
        first: packet.Input,
        now_ms: u64,
    ) !Feed {
        var indices: [packet.parameters_max]packet.Parameter = undefined;
        const causes = try packet.parse_parameters(first.value, &indices);
        for (causes.items) |cause| {
            if (cause.kind != 3) continue;
            if (causes.value(cause).len != 4) return error.SctpInvalidParameter;
            if (self.phase != .cookie_echoed) return .{};
            if (self.stale_restarts == 3) return self.fail(error.SctpStaleCookieExhausted);
            try self.make_initial_flight();
            self.stale_restarts += 1;
            self.phase = .cookie_wait;
            self.negotiated = null;
            self.retry_at_ms = now_ms;
            self.rto_ms = self.options.rto_ms;
            self.transmissions = 0;
            return .{};
        }
        return if (self.phase == .established) .{ .remaining = message } else .{};
    }

    fn receive_abort(self: *Handshake, message: packet.Message, input: packet.Input) !Feed {
        if (self.phase == .listening) return error.SctpUnexpectedChunk;
        var expected = self.options.local_tag;
        if (input.flags & 1 != 0) {
            const peer = self.negotiated orelse return error.SctpWrongVerificationTag;
            expected = peer.remote_tag;
        }
        if (message.header.verification_tag != expected) return error.SctpWrongVerificationTag;
        var causes: [packet.parameters_max]packet.Parameter = undefined;
        _ = try packet.parse_parameters(input.value, &causes);
        return self.fail(error.SctpPeerAborted);
    }

    fn queue_stale_cookie(self: *Handshake, state: cookie.State, now_ms: u64) !void {
        const late_ms = now_ms - state.issued_ms - state.lifetime_ms;
        const bounded_ms: u64 = @min(late_ms, std.math.maxInt(u32));
        const late_us: u32 = @intCast(@min(bounded_ms * 1000, std.math.maxInt(u32)));
        var cause: [8]u8 = .{ 0, 3, 0, 8, 0, 0, 0, 0 };
        std.mem.writeInt(u32, cause[4..8], @intCast(late_us), .big);
        const bytes = try self.encode(
            state.remote_tag,
            &.{.{ .kind = 9, .value = &cause }},
            &self.reply,
        );
        self.reply_len = @intCast(bytes.len);
    }

    fn make_initial_flight(self: *Handshake) !void {
        var body: [24]u8 = undefined;
        const chunk = try chunks.encode_init(self.initial_options(.{
            .parameters = if (self.options.reconfiguration) &.{reconfiguration_parameter} else &.{},
        }), &body);
        const encoded = try self.encode(0, &.{chunk}, &self.flight);
        self.flight_len = @intCast(encoded.len);
    }

    fn initial_options(self: *const Handshake, options: struct {
        parameters: []const packet.ParameterInput = &.{},
        acknowledgement: bool = false,
    }) chunks.InitEncoding {
        return .{
            .initiate_tag = self.options.local_tag,
            .receiver_window_bytes = self.options.receiver_window_bytes,
            .outbound_streams = self.options.outbound_streams,
            .inbound_streams = self.options.inbound_streams,
            .initial_tsn = self.options.initial_tsn,
            .parameters = options.parameters,
            .acknowledgement = options.acknowledgement,
        };
    }

    fn negotiate(self: *const Handshake, peer: chunks.Init, options: struct {
        now_ms: u64,
        reconfiguration: bool,
    }) cookie.State {
        return .{
            .issued_ms = options.now_ms,
            .lifetime_ms = self.options.cookie_lifetime_ms,
            .local_tag = self.options.local_tag,
            .remote_tag = peer.initiate_tag,
            .local_tsn = self.options.initial_tsn,
            .remote_tsn = peer.initial_tsn,
            .local_window_bytes = self.options.receiver_window_bytes,
            .remote_window_bytes = peer.receiver_window_bytes,
            .outbound_streams = @min(self.options.outbound_streams, peer.inbound_streams),
            .inbound_streams = @min(self.options.inbound_streams, peer.outbound_streams),
            .local_port = self.options.local_port,
            .remote_port = self.options.remote_port,
            .reconfiguration = self.options.reconfiguration and options.reconfiguration,
        };
    }

    fn encode(
        self: *const Handshake,
        tag: u32,
        inputs: []const packet.Input,
        output: []u8,
    ) ![]const u8 {
        return packet.encode(.{
            .header = .{
                .source_port = self.options.local_port,
                .destination_port = self.options.remote_port,
                .verification_tag = tag,
            },
            .chunks = inputs,
        }, output[0..@min(output.len, self.options.mtu_bytes)]);
    }

    fn advance(self: *Handshake, now_ms: u64) !void {
        if (self.failure) |failure| return failure;
        if (self.phase == .closed) return error.SctpClosed;
        if (now_ms > std.math.maxInt(u64) - 1048576) return error.TimeOverflow;
        if (now_ms < self.last_ms) return error.ClockWentBackwards;
        if (self.phase != .established and now_ms >= self.deadline_ms)
            return self.fail(error.SctpHandshakeTimeout);
        self.last_ms = now_ms;
    }

    fn check_buffer(self: *const Handshake, bytes: []const u8) !void {
        if (packet.overlap(bytes, std.mem.asBytes(self))) return error.SctpAliasedBuffer;
    }

    fn clear_flight(self: *Handshake) void {
        self.flight_len = 0;
        std.crypto.secureZero(u8, &self.flight);
    }

    fn fail(self: *Handshake, failure: anyerror) anyerror {
        self.stop(failure);
        return self.failure.?;
    }

    fn stop(self: *Handshake, failure: ?anyerror) void {
        if (self.phase == .closed) return;
        self.phase = .closed;
        self.failure = failure;
        self.negotiated = null;
        self.reply_len = 0;
        self.clear_flight();
        std.crypto.secureZero(u8, &self.reply);
        std.crypto.secureZero(u8, &self.options.authentication.key);
    }
};

fn fixed_initial(input: packet.Input) !chunks.Init {
    if (input.value.len < 16) return error.SctpTruncated;
    var parameters_empty: [0]packet.Parameter = .{};
    return chunks.decode_init(.{
        .kind = input.kind,
        .flags = input.flags,
        .value = input.value[0..16],
    }, &parameters_empty);
}

fn validate_bundle(message: packet.Message) !void {
    for (message.chunks, 0..) |chunk, index| {
        if ((chunk.kind == 1 or chunk.kind == 2 or chunk.kind == 14) and message.chunks.len != 1)
            return error.SctpInvalidBundle;
        if ((chunk.kind == 10 or chunk.kind == 11) and index != 0)
            return error.SctpInvalidBundle;
    }
}

fn remainder(message: packet.Message) ?packet.Message {
    if (message.chunks.len == 1) return null;
    var result = message;
    result.chunks = result.chunks[1..];
    return result;
}

fn same_association(first: cookie.State, second: cookie.State) bool {
    return first.local_tag == second.local_tag and first.remote_tag == second.remote_tag and
        first.local_tsn == second.local_tsn and first.remote_tsn == second.remote_tsn and
        first.reconfiguration == second.reconfiguration;
}

const reconfiguration_parameter: packet.ParameterInput = .{ .kind = 0x8008, .value = "\x82" };

fn unrecognized_cause(parsed: parameters.Parsed, output: []u8) ![]const u8 {
    var inputs: [parameters.reports_max]packet.ParameterInput = undefined;
    for (parsed.reports[0..parsed.reports_count], 0..) |range, index| {
        const bytes = parsed.value(range);
        inputs[index] = .{
            .kind = std.mem.readInt(u16, bytes[0..2], .big),
            .value = bytes[4..],
        };
    }
    if (output.len < 4) return error.BufferTooSmall;
    const bytes = try packet.encode_parameters(inputs[0..parsed.reports_count], output[4..]);
    std.mem.writeInt(u16, output[0..2], 8, .big);
    std.mem.writeInt(u16, output[2..4], @intCast(bytes.len + 4), .big);
    return output[0 .. bytes.len + 4];
}

fn copy(bytes: []const u8, output: []u8) ![]const u8 {
    if (output.len < bytes.len) return error.BufferTooSmall;
    @memcpy(output[0..bytes.len], bytes);
    return output[0..bytes.len];
}

fn validate_options(options: Options) !void {
    if (options.now_ms > std.math.maxInt(u64) - 1048576) return error.TimeOverflow;
    if (options.timeout_ms == 0 or options.timeout_ms > 120000 or
        options.cookie_lifetime_ms == 0 or options.cookie_lifetime_ms > 60000 or
        options.rto_ms < 100 or options.rto_ms > 60000) return error.SctpInvalidTimeout;
    if (options.local_port == 0 or options.remote_port == 0) return error.SctpInvalidPort;
    if (options.local_tag == 0) return error.SctpInvalidInitiateTag;
    if (options.outbound_streams == 0 or options.outbound_streams > streams_max or
        options.inbound_streams == 0 or options.inbound_streams > streams_max)
        return error.SctpInvalidStreamCount;
    if (options.receiver_window_bytes < 1500 or options.receiver_window_bytes > 65536)
        return error.SctpInvalidReceiverWindow;
    if (options.mtu_bytes < 256 or options.mtu_bytes > datagram_bytes_max)
        return error.SctpInvalidMtu;
}

const Fixture = struct {
    first: Handshake,
    second: Handshake,
    first_bytes: [datagram_bytes_max]u8 = undefined,
    second_bytes: [datagram_bytes_max]u8 = undefined,
    indices: [packet.chunks_max]packet.Chunk = undefined,
    now_ms: u64 = 0,

    fn init(simultaneous: bool) !Fixture {
        const first = try Handshake.init(.{
            .authentication = .{ .key = @splat(1), .binding = @splat(2) },
            .local_port = 5000,
            .remote_port = 5001,
            .local_tag = 11,
            .initial_tsn = 0xffffffff,
            .now_ms = 0,
            .timeout_ms = 60000,
            .role = .initiator,
            .inbound_streams = 4,
        });
        const second = try Handshake.init(.{
            .authentication = .{ .key = @splat(3), .binding = @splat(4) },
            .local_port = 5001,
            .remote_port = 5000,
            .local_tag = 22,
            .initial_tsn = 100,
            .now_ms = 0,
            .timeout_ms = 60000,
            .role = if (simultaneous) .initiator else .responder,
            .outbound_streams = 8,
            .inbound_streams = 2,
        });
        return .{ .first = first, .second = second };
    }

    fn deinit(self: *Fixture) void {
        self.first.cancel();
        self.second.cancel();
    }

    fn exchange(self: *Fixture, dropped_kind: ?u8) !void {
        var dropped = false;
        for (0..600) |_| {
            const first = try self.first.poll(self.now_ms, &self.first_bytes);
            const second = try self.second.poll(self.now_ms, &self.second_bytes);
            if (first) |bytes| {
                if (!dropped and dropped_kind != null and bytes[12] == dropped_kind.?) {
                    dropped = true;
                } else _ = try self.second.receive(.{
                    .bytes = bytes,
                    .now_ms = self.now_ms,
                }, &self.indices);
            }
            if (second) |bytes| {
                if (!dropped and dropped_kind != null and bytes[12] == dropped_kind.?) {
                    dropped = true;
                } else _ = try self.first.receive(.{
                    .bytes = bytes,
                    .now_ms = self.now_ms,
                }, &self.indices);
            }
            if (self.first.phase == .established and self.second.phase == .established and
                self.first.reply_len == 0 and self.second.reply_len == 0)
            {
                if (dropped_kind != null) try std.testing.expect(dropped);
                return;
            }
            self.now_ms += 100;
        }
        return error.TestHandshakeNotEstablished;
    }

    fn until_cookie_echo(self: *Fixture) ![]const u8 {
        const initial = (try self.first.poll(self.now_ms, &self.first_bytes)).?;
        _ = try self.second.receive(.{ .bytes = initial, .now_ms = self.now_ms }, &self.indices);
        try std.testing.expectEqual(Phase.listening, self.second.phase);
        try std.testing.expect(self.second.negotiated == null);
        const response = (try self.second.poll(self.now_ms, &self.second_bytes)).?;
        _ = try self.first.receive(.{ .bytes = response, .now_ms = self.now_ms }, &self.indices);
        return (try self.first.poll(self.now_ms, &self.first_bytes)).?;
    }
};

test "SCTP association: RE-CONFIG capability requires both peers and survives cookie exchange" {
    for ([_]bool{ false, true }) |supported| {
        var fixture = try Fixture.init(false);
        defer fixture.deinit();
        fixture.first.options.reconfiguration = true;
        fixture.second.options.reconfiguration = supported;
        try fixture.first.make_initial_flight();
        try fixture.exchange(null);
        try std.testing.expectEqual(supported, fixture.first.negotiated.?.reconfiguration);
        try std.testing.expectEqual(supported, fixture.second.negotiated.?.reconfiguration);
    }
}

test "SCTP association: reflected SHUTDOWN COMPLETE checks the peer tag and remains unbundled" {
    var fixture = try Fixture.init(false);
    defer fixture.deinit();
    try fixture.exchange(null);
    const state = fixture.first.negotiated.?;
    const bytes = try packet.encode(.{
        .header = .{
            .source_port = state.remote_port,
            .destination_port = state.local_port,
            .verification_tag = state.remote_tag,
        },
        .chunks = &.{.{ .kind = 14, .flags = 1, .value = "" }},
    }, &fixture.second_bytes);
    const feed = try fixture.first.receive(.{
        .bytes = bytes,
        .now_ms = fixture.now_ms,
    }, &fixture.indices);
    try std.testing.expectEqual(@as(u8, 14), feed.remaining.?.chunks[0].kind);
    const wrong = try packet.encode(.{
        .header = .{
            .source_port = state.remote_port,
            .destination_port = state.local_port,
            .verification_tag = state.local_tag,
        },
        .chunks = &.{.{ .kind = 14, .flags = 1, .value = "" }},
    }, &fixture.second_bytes);
    try std.testing.expectError(error.SctpWrongVerificationTag, fixture.first.receive(.{
        .bytes = wrong,
        .now_ms = fixture.now_ms,
    }, &fixture.indices));
}

test "SCTP association: user cancellation encodes its bounded reason and clears cookie keys" {
    var fixture = try Fixture.init(false);
    defer fixture.deinit();
    try fixture.exchange(null);
    const oversized: [65]u8 = @splat('x');
    try std.testing.expectError(error.SctpAbortReasonTooLarge, fixture.first.abort_with_reason(.{
        .now_ms = fixture.now_ms,
        .reason = &oversized,
    }, &fixture.first_bytes));
    const bytes = try fixture.first.abort_with_reason(.{
        .now_ms = fixture.now_ms,
        .reason = "fixture cancellation",
    }, &fixture.first_bytes);
    const message = try packet.parse(bytes, &fixture.indices);
    var causes: [1]packet.Parameter = undefined;
    const parsed = try packet.parse_parameters(message.value(message.chunks[0]).value, &causes);
    try std.testing.expectEqual(@as(u16, 12), parsed.items[0].kind);
    try std.testing.expectEqualStrings("fixture cancellation", parsed.value(parsed.items[0]));
    try std.testing.expect(std.mem.allEqual(u8, &fixture.first.options.authentication.key, 0));
    try std.testing.expect(fixture.first.negotiated == null);
    try std.testing.expectError(error.SctpPeerAborted, fixture.second.receive(.{
        .bytes = bytes,
        .now_ms = fixture.now_ms,
    }, &fixture.indices));
}

test "SCTP association: successful closure erases identity without an abort packet" {
    var fixture = try Fixture.init(false);
    defer fixture.deinit();
    try std.testing.expectError(error.SctpNotEstablished, fixture.first.finish());
    try fixture.exchange(null);
    const bytes = try packet.encode(.{
        .header = .{
            .source_port = fixture.first.options.remote_port,
            .destination_port = fixture.first.options.local_port,
            .verification_tag = fixture.first.options.local_tag,
        },
        .chunks = &.{ .{ .kind = 14, .value = "" }, .{ .kind = 8, .value = "" } },
    }, &fixture.second_bytes);
    try std.testing.expectError(error.SctpInvalidBundle, fixture.first.receive(.{
        .bytes = bytes,
        .now_ms = fixture.now_ms,
    }, &fixture.indices));
    try fixture.first.finish();
    try std.testing.expectEqual(Phase.closed, fixture.first.phase);
    try std.testing.expect(fixture.first.negotiated == null);
    try std.testing.expect(fixture.first.failure == null);
    try std.testing.expectEqual(@as(u16, 0), fixture.first.reply_len);
    try std.testing.expect(std.mem.allEqual(u8, &fixture.first.options.authentication.key, 0));
    try std.testing.expectError(
        error.SctpClosed,
        fixture.first.poll(fixture.now_ms, &fixture.first_bytes),
    );
}

test "SCTP establishment: four-way cookie exchange negotiates bounded streams without server TCB" {
    var fixture = try Fixture.init(false);
    defer fixture.deinit();
    const echoed = try fixture.until_cookie_echo();
    try std.testing.expectEqual(Phase.cookie_echoed, fixture.first.phase);
    const accepted = try fixture.second.receive(.{
        .bytes = echoed,
        .now_ms = 0,
    }, &fixture.indices);
    try std.testing.expect(accepted.established_now);
    const ack = (try fixture.second.poll(0, &fixture.second_bytes)).?;
    try std.testing.expectEqual(@as(u8, 11), ack[12]);
    const completed = try fixture.first.receive(.{ .bytes = ack, .now_ms = 0 }, &fixture.indices);
    try std.testing.expect(completed.established_now);
    const first = fixture.first.negotiated.?;
    const second = fixture.second.negotiated.?;
    try std.testing.expectEqual(@as(u16, 2), first.outbound_streams);
    try std.testing.expectEqual(@as(u16, 4), first.inbound_streams);
    try std.testing.expectEqual(first.outbound_streams, second.inbound_streams);
    try std.testing.expectEqual(first.inbound_streams, second.outbound_streams);
    try std.testing.expectEqual(@as(u32, 0xffffffff), second.remote_tsn);
}

test "SCTP establishment: each lost leg recovers and duplicate cookies are idempotent" {
    for ([_]u8{ 1, 2, 10, 11 }) |kind| {
        var fixture = try Fixture.init(false);
        defer fixture.deinit();
        try fixture.exchange(kind);
        try std.testing.expectEqual(Phase.established, fixture.first.phase);
        try std.testing.expectEqual(Phase.established, fixture.second.phase);
    }
    var fixture = try Fixture.init(false);
    defer fixture.deinit();
    const echoed = try fixture.until_cookie_echo();
    _ = try fixture.second.receive(.{ .bytes = echoed, .now_ms = 0 }, &fixture.indices);
    _ = try fixture.second.poll(0, &fixture.second_bytes);
    const duplicate = try fixture.second.receive(.{
        .bytes = echoed,
        .now_ms = 40000,
    }, &fixture.indices);
    try std.testing.expect(!duplicate.established_now);
    try std.testing.expectEqual(@as(u64, 0), fixture.second.negotiated.?.issued_ms);
    const ack = (try fixture.second.poll(40000, &fixture.second_bytes)).?;
    try std.testing.expectEqual(@as(u8, 11), ack[12]);
}

test "SCTP establishment: simultaneous initiators converge using unchanged tags and TSNs" {
    var fixture = try Fixture.init(true);
    defer fixture.deinit();
    const first_init = (try fixture.first.poll(0, &fixture.first_bytes)).?;
    const second_init = (try fixture.second.poll(0, &fixture.second_bytes)).?;
    _ = try fixture.second.receive(.{ .bytes = first_init, .now_ms = 0 }, &fixture.indices);
    _ = try fixture.first.receive(.{ .bytes = second_init, .now_ms = 0 }, &fixture.indices);
    try fixture.exchange(null);
    try std.testing.expectEqual(@as(u32, 11), fixture.first.negotiated.?.local_tag);
    try std.testing.expectEqual(@as(u32, 22), fixture.first.negotiated.?.remote_tag);
    try std.testing.expectEqual(@as(u32, 0xffffffff), fixture.second.negotiated.?.remote_tsn);
}

test "SCTP establishment: stale authenticated cookie reports error then bounded client restarts" {
    var fixture = try Fixture.init(false);
    defer fixture.deinit();
    fixture.second.options.cookie_lifetime_ms = 1000;
    const echoed = try fixture.until_cookie_echo();
    _ = try fixture.second.receive(.{ .bytes = echoed, .now_ms = 1000 }, &fixture.indices);
    try std.testing.expectEqual(Phase.listening, fixture.second.phase);
    const report = (try fixture.second.poll(1000, &fixture.second_bytes)).?;
    try std.testing.expectEqual(@as(u8, 9), report[12]);
    _ = try fixture.first.receive(.{ .bytes = report, .now_ms = 1000 }, &fixture.indices);
    try std.testing.expectEqual(Phase.cookie_wait, fixture.first.phase);
    try std.testing.expectEqual(@as(u8, 1), fixture.first.stale_restarts);
    fixture.now_ms = 1000;
    try fixture.exchange(null);
}

test "SCTP establishment: late cookie error uses wide multiplication for microseconds" {
    var fixture = try Fixture.init(false);
    defer fixture.deinit();
    fixture.second.options.cookie_lifetime_ms = 1000;
    const echoed = try fixture.until_cookie_echo();
    _ = try fixture.second.receive(.{ .bytes = echoed, .now_ms = 11000 }, &fixture.indices);
    const report = (try fixture.second.poll(11000, &fixture.second_bytes)).?;
    try std.testing.expectEqual(@as(u32, 10000000), std.mem.readInt(u32, report[20..24], .big));
    try std.testing.expect(fixture.second.negotiated == null);
}

test "SCTP establishment: cookie tampering wrong binding and wrong endpoint never establish" {
    var fixture = try Fixture.init(false);
    defer fixture.deinit();
    const echoed = try fixture.until_cookie_echo();
    const message = try packet.parse(echoed, &fixture.indices);
    const input = message.value(message.chunks[0]);
    var changed: [cookie.encoded_bytes]u8 = input.value[0..cookie.encoded_bytes].*;
    changed[16] ^= 1;
    var output: [datagram_bytes_max]u8 = undefined;
    const forged = try packet.encode(.{
        .header = message.header,
        .chunks = &.{.{ .kind = 10, .value = &changed }},
    }, &output);
    try std.testing.expectError(error.SctpInvalidCookie, fixture.second.receive(.{
        .bytes = forged,
        .now_ms = 0,
    }, &fixture.indices));
    fixture.second.options.authentication.binding[0] ^= 1;
    try std.testing.expectError(error.SctpCookieWrongBinding, fixture.second.receive(.{
        .bytes = echoed,
        .now_ms = 0,
    }, &fixture.indices));
    try std.testing.expect(fixture.second.negotiated == null);
    try std.testing.expectEqual(@as(u16, 0), fixture.second.reply_len);
    fixture.second.options.authentication.binding[0] ^= 1;
    var state = try cookie.authenticate(input.value, fixture.second.options.authentication);
    state.local_port = 5002;
    const wrong_endpoint = try cookie.seal(state, fixture.second.options.authentication, &changed);
    const wrong = try packet.encode(.{
        .header = message.header,
        .chunks = &.{.{ .kind = 10, .value = wrong_endpoint }},
    }, &output);
    try std.testing.expectError(error.SctpCookieWrongEndpoint, fixture.second.receive(.{
        .bytes = wrong,
        .now_ms = 0,
    }, &fixture.indices));
}

test "SCTP establishment: backpressure and aliases preserve output and timeout erases cookie key" {
    var fixture = try Fixture.init(false);
    defer fixture.deinit();
    try std.testing.expectError(
        error.BufferTooSmall,
        fixture.first.poll(0, fixture.first_bytes[0..1]),
    );
    try std.testing.expectEqual(@as(u8, 0), fixture.first.transmissions);
    try std.testing.expectError(
        error.SctpAliasedBuffer,
        fixture.first.poll(0, std.mem.asBytes(&fixture.first)),
    );
    const initial = (try fixture.first.poll(0, &fixture.first_bytes)).?;
    _ = try fixture.second.receive(.{ .bytes = initial, .now_ms = 0 }, &fixture.indices);
    try std.testing.expectError(error.SctpOutputBusy, fixture.second.receive(.{
        .bytes = initial,
        .now_ms = 0,
    }, &fixture.indices));
    try std.testing.expectError(error.SctpHandshakeTimeout, fixture.second.tick(60000));
    fixture.second.cancel();
    try std.testing.expect(std.mem.allEqual(u8, &fixture.second.options.authentication.key, 0));
    try std.testing.expectError(
        error.SctpHandshakeTimeout,
        fixture.second.poll(0, &fixture.second_bytes),
    );
}

test "SCTP establishment: data waits for cookie and authenticated abort closes both endpoints" {
    var fixture = try Fixture.init(false);
    defer fixture.deinit();
    const data = try packet.encode(.{
        .header = .{ .source_port = 5000, .destination_port = 5001, .verification_tag = 22 },
        .chunks = &.{.{ .kind = 0, .flags = 3, .value = "not admitted" }},
    }, &fixture.first_bytes);
    try std.testing.expectError(error.SctpNotEstablished, fixture.second.receive(.{
        .bytes = data,
        .now_ms = 0,
    }, &fixture.indices));
    try fixture.exchange(null);
    const aborted = try fixture.first.abort(fixture.now_ms, &fixture.first_bytes);
    try std.testing.expectError(error.SctpPeerAborted, fixture.second.receive(.{
        .bytes = aborted,
        .now_ms = fixture.now_ms,
    }, &fixture.indices));
    try std.testing.expectEqual(Phase.closed, fixture.first.phase);
    try std.testing.expectEqual(Phase.closed, fixture.second.phase);
}

test "SCTP establishment: bounded hostile and checksum-valid packets across handshake phases fuzz" {
    try std.testing.fuzz({}, fuzz_handshake, .{});
}

test "SCTP establishment: packet and retry exhaustion close and preserve first failure" {
    var fixture = try Fixture.init(false);
    defer fixture.deinit();
    fixture.second.received = packets_max - 1;
    const initial = (try fixture.first.poll(0, &fixture.first_bytes)).?;
    _ = try fixture.second.receive(.{ .bytes = initial, .now_ms = 0 }, &fixture.indices);
    _ = try fixture.second.poll(0, &fixture.second_bytes);
    try std.testing.expectError(error.SctpPacketsExhausted, fixture.second.receive(.{
        .bytes = initial,
        .now_ms = 0,
    }, &fixture.indices));
    fixture.first.transmissions = transmissions_max;
    fixture.first.retry_at_ms = 0;
    try std.testing.expectError(
        error.SctpRetriesExhausted,
        fixture.first.poll(0, &fixture.first_bytes),
    );
    try std.testing.expect(std.mem.allEqual(u8, &fixture.first.options.authentication.key, 0));
    try std.testing.expect(std.mem.allEqual(u8, &fixture.second.options.authentication.key, 0));
}

test "SCTP establishment: an established association accepts more than the handshake budget" {
    var fixture = try Fixture.init(false);
    defer fixture.deinit();
    try fixture.exchange(null);
    const state = fixture.first.negotiated.?;
    const data = try packet.encode(.{
        .header = .{
            .source_port = state.remote_port,
            .destination_port = state.local_port,
            .verification_tag = state.local_tag,
        },
        .chunks = &.{.{ .kind = 0, .flags = 3, .value = "established data" }},
    }, &fixture.second_bytes);
    const received_before = fixture.first.received;
    for (0..packets_max + 1) |_| {
        const feed = try fixture.first.receive(.{
            .bytes = data,
            .now_ms = fixture.now_ms,
        }, &fixture.indices);
        try std.testing.expectEqual(@as(u8, 0), feed.remaining.?.chunks[0].kind);
    }
    try std.testing.expectEqual(Phase.established, fixture.first.phase);
    try std.testing.expectEqual(received_before, fixture.first.received);
}

fn fuzz_handshake(_: void, smith: *std.testing.Smith) !void {
    var fixture = try Fixture.init(false);
    defer fixture.deinit();
    var source: [datagram_bytes_max + 1]u8 = undefined;
    const phase = smith.index(3);
    var bytes: []u8 = undefined;
    if (phase == 0) {
        const initial = (try fixture.first.poll(0, &fixture.first_bytes)).?;
        bytes = source[0..initial.len];
        @memcpy(bytes, initial);
    } else {
        const echoed = try fixture.until_cookie_echo();
        bytes = source[0..echoed.len];
        @memcpy(bytes, echoed);
        if (phase == 2) {
            _ = try fixture.second.receive(.{ .bytes = echoed, .now_ms = 0 }, &fixture.indices);
            _ = try fixture.second.poll(0, &fixture.second_bytes);
        }
    }
    if (smith.value(bool)) {
        bytes = source[0..smith.index(source.len + 1)];
        for (bytes) |*byte| byte.* = smith.value(u8);
    } else if (smith.value(bool)) bytes[smith.index(bytes.len)] ^= smith.value(u8);
    if (bytes.len >= 12 and smith.value(bool)) {
        @memset(bytes[8..12], 0);
        const crc = std.hash.crc.@"CRC-32/ISCSI".hash(bytes);
        std.mem.writeInt(u32, bytes[8..12], crc, .little);
    }
    const now_ms = smith.index(70001);
    _ = fixture.second.receive(.{ .bytes = bytes, .now_ms = now_ms }, &fixture.indices) catch {};
    if (fixture.second.phase == .established) {
        const state = fixture.second.negotiated.?;
        try std.testing.expectEqual(fixture.first.options.local_tag, state.remote_tag);
        try std.testing.expect(state.inbound_streams <= streams_max);
        try std.testing.expect(state.outbound_streams <= streams_max);
    }
    const failure = fixture.second.failure;
    fixture.second.cancel();
    try std.testing.expect(std.mem.allEqual(u8, &fixture.second.options.authentication.key, 0));
    if (failure) |expected| try std.testing.expectEqual(expected, fixture.second.failure.?);
}
