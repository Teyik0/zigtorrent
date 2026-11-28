const std = @import("std");
const dcep = @import("dcep.zig");
const packet = @import("packet.zig");
const send = @import("send.zig");

pub const Role = enum { client, server };
pub const Phase = enum { unused, opening, acknowledging, open, closing, closed };
pub const Kind = enum { text, binary };
pub const Options = struct { role: Role, inbound_streams: u16, outbound_streams: u16 };
pub const Incoming = struct {
    bytes: []const u8,
    stream: u16,
    ppid: u32,
    unordered: bool,
};
pub const User = struct { bytes: []const u8, kind: Kind };
pub const Event = union(enum) { none, opened: dcep.Open, data: User };

pub const Channel = struct {
    options: Options,
    phase: Phase = .unused,
    stream: ?u16 = null,
    unordered: bool = false,
    control: [dcep.message_bytes_max]u8 = undefined,
    control_len: u16 = 0,
    control_admitted: bool = false,
    local_opener: bool = false,
    ack_received: bool = false,
    abort_required: bool = false,
    canceled: bool = false,
    incoming_reset: bool = false,
    outgoing_reset: bool = false,
    close_reason: ?anyerror = null,

    pub fn init(options: Options) !Channel {
        if (options.inbound_streams == 0 or options.inbound_streams > send.streams_max or
            options.outbound_streams == 0 or options.outbound_streams > send.streams_max)
            return error.DcepInvalidStreamCount;
        return .{ .options = options };
    }

    pub fn open(self: *Channel, stream: u16, value: dcep.Open) !void {
        if (self.canceled) return error.DcepCanceled;
        if (self.phase != .unused and self.phase != .closed) return error.DcepChannelBusy;
        try self.check_stream(stream);
        if (!self.local_stream(stream)) return error.DcepWrongStreamParity;
        try check_reliability(value.channel_type);
        try self.check_buffer(value.label);
        try self.check_buffer(value.protocol);
        const bytes = try dcep.encode_open(value, &self.control);
        self.begin(stream, value.channel_type);
        self.phase = .opening;
        self.local_opener = true;
        self.control_len = @intCast(bytes.len);
    }

    pub fn receive(self: *Channel, input: Incoming) !Event {
        if (self.canceled) return error.DcepCanceled;
        try self.check_buffer(input.bytes);
        if (self.phase == .closed and input.ppid != dcep.ppid) return error.DcepChannelClosed;
        self.check_stream(input.stream) catch |err| return self.reject(input.stream, err);
        if (input.ppid == dcep.ppid) {
            if (input.unordered) return self.reject(input.stream, error.DcepUnorderedControl);
            const message = dcep.decode(input.bytes) catch |err| {
                return self.reject(input.stream, err);
            };
            return switch (message) {
                .open => |value| self.receive_open(input.stream, value),
                .ack => self.receive_ack(input.stream),
            };
        }
        return self.receive_user(input);
    }

    pub fn next_control(self: *const Channel) ?send.Message {
        if (self.control_len == 0 or self.phase == .closing or self.phase == .closed) return null;
        return .{
            .bytes = self.control[0..self.control_len],
            .stream = self.stream.?,
            .ppid = dcep.ppid,
        };
    }

    pub fn admit_control(self: *Channel) !void {
        if (self.control_len == 0) return error.DcepNoPendingControl;
        if (self.phase != .opening and self.phase != .acknowledging)
            return error.DcepChannelClosing;
        self.control_len = 0;
        self.control_admitted = true;
        if (self.phase == .acknowledging) self.phase = .open;
        std.crypto.secureZero(u8, &self.control);
    }

    pub fn user_message(self: *const Channel, value: User) !send.Message {
        if (self.phase != .open) return error.DcepChannelNotOpen;
        try self.check_buffer(value.bytes);
        if (value.bytes.len > send.message_bytes_max) return error.DcepMessageTooLarge;
        if (value.kind == .text and !std.unicode.utf8ValidateSlice(value.bytes))
            return error.DcepInvalidUtf8;
        const empty = value.bytes.len == 0;
        return .{
            .bytes = if (empty) "\x00" else value.bytes,
            .stream = self.stream.?,
            .ppid = switch (value.kind) {
                .text => if (empty) 56 else 51,
                .binary => if (empty) 57 else 53,
            },
            .unordered = self.unordered,
        };
    }

    pub fn close(self: *Channel) !void {
        if (self.phase == .unused or self.phase == .closed) return error.DcepChannelClosed;
        if (self.phase == .closing) return;
        self.phase = .closing;
        self.control_len = 0;
        std.crypto.secureZero(u8, &self.control);
    }

    pub fn reset(self: *Channel, direction: enum { incoming, outgoing }) !bool {
        if (self.canceled) return error.DcepCanceled;
        if (self.abort_required) return error.DcepAssociationAbortRequired;
        if (self.stream == null) return error.DcepChannelClosed;
        if (self.phase == .closed) return false;
        try self.close();
        switch (direction) {
            .incoming => self.incoming_reset = true,
            .outgoing => self.outgoing_reset = true,
        }
        if (!self.incoming_reset or !self.outgoing_reset) return false;
        self.phase = .closed;
        return true;
    }

    pub fn cancel(self: *Channel) void {
        self.canceled = true;
        self.close_reason = self.close_reason orelse error.DcepCanceled;
        self.phase = .closed;
        self.control_len = 0;
        std.crypto.secureZero(u8, &self.control);
    }

    fn receive_open(self: *Channel, stream: u16, value: dcep.Open) !Event {
        if (self.phase != .unused and self.phase != .closed)
            return self.reject(stream, error.DcepChannelBusy);
        if (self.local_stream(stream)) return self.reject(stream, error.DcepWrongStreamParity);
        check_reliability(value.channel_type) catch |err| return self.reject(stream, err);
        self.begin(stream, value.channel_type);
        self.phase = .acknowledging;
        self.control_len = 1;
        self.control[0] = 2;
        return .{ .opened = value };
    }

    fn receive_ack(self: *Channel, stream: u16) !Event {
        if (self.stream != stream or !self.local_opener or !self.control_admitted or
            (self.phase != .opening and self.phase != .open and self.phase != .closing))
            return self.reject(stream, error.DcepUnexpectedAck);
        self.ack_received = true;
        if (self.phase != .closing) self.phase = .open;
        return .none;
    }

    fn receive_user(self: *Channel, input: Incoming) !Event {
        const opening = self.phase == .opening and self.control_admitted;
        const draining = self.phase == .closing and !self.incoming_reset;
        if (self.stream != input.stream or
            (self.phase != .open and self.phase != .acknowledging and !opening and !draining))
            return self.reject(input.stream, error.DcepChannelNotOpen);
        if (input.unordered and !self.unordered)
            return self.reject(input.stream, error.DcepUnexpectedUnorderedData);
        if (input.bytes.len > send.message_bytes_max)
            return self.reject(input.stream, error.DcepMessageTooLarge);
        const kind: Kind = switch (input.ppid) {
            51, 56 => .text,
            53, 57 => .binary,
            else => return self.reject(input.stream, error.DcepUnsupportedPpid),
        };
        const bytes = if (input.ppid == 56 or input.ppid == 57) input.bytes[0..0] else input.bytes;
        if (kind == .text and !std.unicode.utf8ValidateSlice(bytes))
            return self.reject(input.stream, error.DcepInvalidUtf8);
        if (opening) self.phase = .open;
        return .{ .data = .{ .bytes = bytes, .kind = kind } };
    }

    fn begin(self: *Channel, stream: u16, kind: dcep.ChannelType) void {
        self.stream = stream;
        self.unordered = kind == .reliable_unordered;
        self.control_admitted = false;
        self.local_opener = false;
        self.ack_received = false;
        self.abort_required = false;
        self.incoming_reset = false;
        self.outgoing_reset = false;
        self.close_reason = null;
    }

    fn local_stream(self: *const Channel, stream: u16) bool {
        return stream % 2 == @as(u16, if (self.options.role == .client) 0 else 1);
    }

    fn check_stream(self: *const Channel, stream: u16) !void {
        if (stream >= self.options.inbound_streams or stream >= self.options.outbound_streams)
            return error.DcepInvalidStream;
    }

    fn check_buffer(self: *const Channel, bytes: []const u8) !void {
        if (packet.overlap(bytes, std.mem.asBytes(self))) return error.DcepAliasedBuffer;
    }

    fn reject(self: *Channel, stream: u16, failure: anyerror) anyerror {
        if (self.close_reason == null) self.close_reason = failure;
        if ((self.stream != null and self.stream != stream) or
            stream >= self.options.inbound_streams or stream >= self.options.outbound_streams)
            self.abort_required = true;
        if (self.stream == null) self.stream = stream;
        self.phase = .closing;
        self.control_len = 0;
        std.crypto.secureZero(u8, &self.control);
        return failure;
    }
};

fn check_reliability(kind: dcep.ChannelType) !void {
    switch (kind) {
        .reliable, .reliable_unordered => {},
        else => return error.DcepPartialReliabilityAbsent,
    }
}

const client_options: Options = .{ .role = .client, .inbound_streams = 16, .outbound_streams = 16 };
const test_open: dcep.Open = .{
    .channel_type = .reliable,
    .priority = 256,
    .reliability_parameter = 0,
    .label = "webtorrent",
    .protocol = "",
};

fn incoming(stream: u16, ppid: u32, bytes: []const u8) Incoming {
    return .{ .bytes = bytes, .stream = stream, .ppid = ppid, .unordered = false };
}

test "DCEP channel: remote OPEN queues reliable ACK and admits early data without fake openness" {
    var channel = try Channel.init(client_options);
    var body: [dcep.message_bytes_max]u8 = undefined;
    const bytes = try dcep.encode_open(test_open, &body);
    const event = try channel.receive(incoming(1, 50, bytes));
    try std.testing.expectEqualStrings("webtorrent", event.opened.label);
    try std.testing.expectEqual(bytes.ptr + 12, event.opened.label.ptr);
    try std.testing.expectEqual(Phase.acknowledging, channel.phase);
    const ack = channel.next_control().?;
    try std.testing.expectEqual(@as(u32, 50), ack.ppid);
    try std.testing.expect(!ack.unordered);
    try std.testing.expectEqualSlices(u8, "\x02", ack.bytes);
    const early = try channel.receive(incoming(1, 53, "early"));
    try std.testing.expectEqualStrings("early", early.data.bytes);
    try std.testing.expectError(error.DcepChannelNotOpen, channel.user_message(.{
        .bytes = "wait",
        .kind = .binary,
    }));
    try channel.admit_control();
    try std.testing.expectEqual(Phase.open, channel.phase);
    try std.testing.expect(channel.next_control() == null);
}

test "DCEP channel: local opener checks DTLS parity and waits for actual peer ACK" {
    for ([_]Role{ .client, .server }) |role| {
        var options = client_options;
        options.role = role;
        var channel = try Channel.init(options);
        const stream: u16 = if (role == .client) 0 else 1;
        try std.testing.expectError(
            error.DcepWrongStreamParity,
            channel.open(stream ^ 1, test_open),
        );
        try channel.open(stream, test_open);
        const control = channel.next_control().?;
        const decoded = try dcep.decode(control.bytes);
        try std.testing.expectEqualStrings("webtorrent", decoded.open.label);
        try channel.admit_control();
        try std.testing.expectEqual(Phase.opening, channel.phase);
        _ = try channel.receive(incoming(stream, 50, "\x02"));
        try std.testing.expectEqual(Phase.open, channel.phase);
        const message = try channel.user_message(.{ .bytes = "payload", .kind = .binary });
        try std.testing.expectEqual(@as(u32, 53), message.ppid);
        try std.testing.expectEqual(stream, message.stream);
    }
}

test "DCEP channel: empty PPIDs UTF8 and reliable unordered payloads preserve the user contract" {
    var channel = try Channel.init(client_options);
    var value = test_open;
    value.channel_type = .reliable_unordered;
    try channel.open(0, value);
    try channel.admit_control();
    _ = try channel.receive(incoming(0, 50, "\x02"));
    for ([_]Kind{ .text, .binary }) |kind| {
        const message = try channel.user_message(.{ .bytes = "", .kind = kind });
        try std.testing.expect(message.unordered);
        try std.testing.expectEqual(@as(u32, if (kind == .text) 56 else 57), message.ppid);
        try std.testing.expectEqualSlices(u8, "\x00", message.bytes);
        const event = try channel.receive(incoming(0, message.ppid, "ignored"));
        try std.testing.expectEqual(@as(usize, 0), event.data.bytes.len);
    }
    try std.testing.expectError(error.DcepInvalidUtf8, channel.user_message(.{
        .bytes = "\xff",
        .kind = .text,
    }));
    const text = try channel.receive(incoming(0, 51, "caf\xc3\xa9"));
    try std.testing.expectEqual(Kind.text, text.data.kind);
    try std.testing.expectEqualStrings("caf\xc3\xa9", text.data.bytes);
}

test "DCEP channel: malformed OPEN unsupported reliability and wrong parity require real reset" {
    for (0..5) |kind| {
        var channel = try Channel.init(client_options);
        var value = test_open;
        if (kind == 1) value.channel_type = .timed;
        var body: [dcep.message_bytes_max]u8 = undefined;
        const bytes = try dcep.encode_open(value, &body);
        var input = incoming(if (kind == 2) 0 else if (kind == 3) 16 else 1, 50, bytes);
        if (kind == 0) input.bytes = bytes[0..3];
        if (kind == 4) input.unordered = true;
        if (channel.receive(input)) |_| return error.TestUnexpectedResult else |_| {}
        try std.testing.expectEqual(Phase.closing, channel.phase);
        try std.testing.expect(channel.close_reason != null);
        try std.testing.expect(channel.next_control() == null);
        if (kind == 3) {
            try std.testing.expectError(
                error.DcepAssociationAbortRequired,
                channel.reset(.incoming),
            );
        } else {
            try std.testing.expect(!try channel.reset(.incoming));
            try std.testing.expect(try channel.reset(.outgoing));
        }
    }
}

test "DCEP channel: duplicate OPEN wrong stream user data and unsupported PPID close explicitly" {
    for (0..4) |kind| {
        var channel = try Channel.init(client_options);
        var body: [dcep.message_bytes_max]u8 = undefined;
        const bytes = try dcep.encode_open(test_open, &body);
        _ = try channel.receive(incoming(1, 50, bytes));
        try channel.admit_control();
        const input = switch (kind) {
            0 => incoming(1, 50, bytes),
            1 => incoming(2, 53, "wrong stream"),
            2 => incoming(1, 52, "deprecated"),
            3 => incoming(1, 51, "\xff"),
            else => return error.TestUnexpectedResult,
        };
        if (channel.receive(input)) |_| return error.TestUnexpectedResult else |_| {}
        try std.testing.expectEqual(Phase.closing, channel.phase);
    }
}

test "DCEP channel: cancellation clears control and completed two-way reset permits reuse" {
    var channel = try Channel.init(client_options);
    try channel.open(0, test_open);
    try channel.close();
    try std.testing.expectError(error.DcepChannelBusy, channel.open(0, test_open));
    try std.testing.expect(!try channel.reset(.outgoing));
    try std.testing.expect(try channel.reset(.incoming));
    try channel.open(0, test_open);
    channel.cancel();
    try std.testing.expectEqual(Phase.closed, channel.phase);
    try std.testing.expect(std.mem.allEqual(u8, &channel.control, 0));
    try std.testing.expectEqual(@as(?anyerror, error.DcepCanceled), channel.close_reason);
    try std.testing.expectError(error.DcepCanceled, channel.open(0, test_open));
}

test "DCEP channel: user data confirms a local opening before the delayed ACK" {
    var channel = try Channel.init(client_options);
    try channel.open(0, test_open);
    try channel.admit_control();
    const event = try channel.receive(incoming(0, 53, "ack overtaken"));
    try std.testing.expectEqualStrings("ack overtaken", event.data.bytes);
    try std.testing.expectEqual(Phase.open, channel.phase);
    _ = try channel.receive(incoming(0, 50, "\x02"));
    _ = try channel.receive(incoming(0, 50, "\x02"));
    try std.testing.expect(channel.ack_received);
}

test "DCEP channel: closing drains assigned data but never admits new output" {
    var channel = try Channel.init(client_options);
    try channel.open(0, test_open);
    try channel.admit_control();
    try channel.close();
    _ = try channel.receive(incoming(0, 50, "\x02"));
    try std.testing.expectEqual(Phase.closing, channel.phase);
    const event = try channel.receive(incoming(0, 53, "assigned before reset"));
    try std.testing.expectEqualStrings("assigned before reset", event.data.bytes);
    try std.testing.expectError(error.DcepChannelNotOpen, channel.user_message(.{
        .kind = .binary,
        .bytes = "new",
    }));
    _ = try channel.reset(.incoming);
    try std.testing.expectError(error.DcepChannelNotOpen, channel.receive(incoming(0, 53, "late")));
}

test "DCEP channel: bounds aliases and duplicate admission preserve pending control" {
    var channel = try Channel.init(client_options);
    var invalid = client_options;
    invalid.inbound_streams = 33;
    try std.testing.expectError(error.DcepInvalidStreamCount, Channel.init(invalid));
    var value = test_open;
    value.label = channel.control[0..1];
    try std.testing.expectError(error.DcepAliasedBuffer, channel.open(0, value));
    try channel.open(0, test_open);
    try std.testing.expectError(error.DcepAliasedBuffer, channel.receive(incoming(
        0,
        50,
        channel.control[0..channel.control_len],
    )));
    try std.testing.expectEqual(Phase.opening, channel.phase);
    try channel.admit_control();
    try std.testing.expectError(error.DcepNoPendingControl, channel.admit_control());
    _ = try channel.receive(incoming(0, 50, "\x02"));
    const oversized = try std.testing.allocator.alloc(u8, send.message_bytes_max + 1);
    defer std.testing.allocator.free(oversized);
    try std.testing.expectError(error.DcepMessageTooLarge, channel.user_message(.{
        .bytes = oversized,
        .kind = .binary,
    }));
    try std.testing.expectEqual(Phase.open, channel.phase);
    try std.testing.expectError(error.DcepMessageTooLarge, channel.receive(incoming(
        0,
        53,
        oversized,
    )));
    try std.testing.expectEqual(Phase.closing, channel.phase);
}

test "DCEP channel: unknown stream failure cannot fake closure of the wrong stream" {
    var channel = try Channel.init(client_options);
    try channel.open(0, test_open);
    try channel.admit_control();
    _ = try channel.receive(incoming(0, 50, "\x02"));
    try std.testing.expectError(
        error.DcepChannelNotOpen,
        channel.receive(incoming(1, 53, "other")),
    );
    try std.testing.expect(channel.abort_required);
    try std.testing.expectError(error.DcepAssociationAbortRequired, channel.reset(.incoming));
    channel.cancel();
    try std.testing.expectEqual(@as(?anyerror, error.DcepChannelNotOpen), channel.close_reason);
}

test "DCEP channel: bounded hostile state controls metadata PPIDs and cancellation fuzz" {
    try std.testing.fuzz({}, fuzz_channel, .{});
}

fn fuzz_channel(_: void, smith: *std.testing.Smith) !void {
    var options = client_options;
    options.role = if (smith.value(bool)) .client else .server;
    var channel = try Channel.init(options);
    var body: [dcep.message_bytes_max + 1]u8 = undefined;
    for (0..64) |_| {
        switch (smith.index(7)) {
            0 => channel = try Channel.init(options),
            1 => {
                var value = test_open;
                value.channel_type = if (smith.value(bool)) .reliable else .reliable_unordered;
                channel.open(@intCast(smith.index(20)), value) catch {};
            },
            2 => {
                const length = smith.index(body.len + 1);
                for (body[0..length]) |*byte| byte.* = smith.value(u8);
                const ppids = [_]u32{ 50, 51, 53, 56, 57, 52, 0 };
                _ = channel.receive(.{
                    .stream = @intCast(smith.index(20)),
                    .ppid = ppids[smith.index(ppids.len)],
                    .unordered = smith.value(bool),
                    .bytes = body[0..length],
                }) catch {};
            },
            3 => if (channel.next_control()) |message| {
                @memcpy(body[0..message.bytes.len], message.bytes);
                _ = try dcep.decode(body[0..message.bytes.len]);
                try channel.admit_control();
            },
            4 => channel.close() catch {},
            5 => {
                _ = channel.reset(if (smith.value(bool)) .incoming else .outgoing) catch {};
            },
            6 => channel.cancel(),
            else => return error.TestUnexpectedResult,
        }
        try std.testing.expect(channel.control_len <= dcep.message_bytes_max);
        if (channel.control_len != 0) {
            try std.testing.expect(channel.stream != null);
            try std.testing.expect(channel.phase == .opening or channel.phase == .acknowledging);
        }
        if (channel.phase == .open) {
            try std.testing.expect(channel.control_admitted);
            try std.testing.expect(channel.stream.? < options.inbound_streams);
            try std.testing.expect(channel.stream.? < options.outbound_streams);
        }
        if (channel.canceled) {
            try std.testing.expectEqual(Phase.closed, channel.phase);
            try std.testing.expect(std.mem.allEqual(u8, &channel.control, 0));
        }
    }
}
