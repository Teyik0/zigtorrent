const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const tcp = @import("../net/tcp.zig");
const wire = @import("../peer/message.zig");
const live_module = @import("stream.zig");
const hash_wire = @import("../peer/hash.zig");

pub const poll_ms = 25;
pub const signal_wait_ms_max = 250;
pub const haves_per_turn_max = 64;
pub const Options = struct { deadline: ?Io.Clock.Timestamp = null, timeout_ms: u32 };

pub const Receiver = struct {
    buffer: []u8,
    layout: wire.Layout,
    options: Options,
    start_bytes: usize = 0,
    buffered_bytes: usize = 0,
    target_bytes: usize = 4,
    ready: bool = false,
    filled: bool = false,
    last_receive_ns: i96,
    wake_ns: ?i96 = null,
    scheduled: bool = false,

    pub fn init(io: Io, layout: wire.Layout, buffer: []u8, options: Options) !Receiver {
        try layout.validate();
        if (buffer.len < 4) return error.BufferTooSmall;
        if (options.timeout_ms == 0 or options.timeout_ms > 60000) return error.InvalidTimeout;
        if (options.deadline) |deadline| {
            if (deadline.clock != .awake) return error.InvalidTimeout;
        }
        return .{
            .buffer = buffer,
            .layout = layout,
            .options = options,
            .last_receive_ns = Io.Clock.awake.now(io).nanoseconds,
        };
    }

    pub fn poll_frame(self: *Receiver, io: Io, channel: tcp.Channel) !?[]const u8 {
        if (self.ready) return error.MessagePending;
        if (try self.buffered_frame()) |frame| return frame;
        self.compact();
        const current_ns = Io.Clock.awake.now(io).nanoseconds;
        const operation_finish_ns = try self.finish_ns(channel);
        if (current_ns < self.last_receive_ns) return error.ClockWentBackwards;
        if (current_ns >= operation_finish_ns) return error.Timeout;
        const poll_ns = current_ns +| poll_ms * std.time.ns_per_ms;
        const wake_ns = if (self.scheduled) self.wake_ns orelse operation_finish_ns else poll_ns;
        self.scheduled = false;
        const poll_finish_ns = @min(operation_finish_ns, @max(wake_ns, current_ns +| 1));
        const timeout: Io.Timeout = .{ .deadline = .{
            .clock = .awake,
            .raw = .fromNanoseconds(poll_finish_ns),
        } };
        while (true) {
            std.debug.assert(self.buffered_bytes < self.buffer.len);
            const free = self.buffer[self.buffered_bytes..];
            const count = channel.read_some(free, timeout) catch |err| {
                if (err != error.Timeout) return err;
                if (Io.Clock.awake.now(io).nanoseconds >= try self.finish_ns(channel))
                    return error.Timeout;
                return null;
            };
            if (count == 0) return if (self.buffered_bytes == 0)
                error.EndOfStream
            else
                error.TruncatedFrame;
            self.filled = count == free.len;
            self.buffered_bytes += count;
            self.last_receive_ns = Io.Clock.awake.now(io).nanoseconds;
            if (try self.buffered_frame()) |frame| return frame;
            if (Io.Clock.awake.now(io).nanoseconds >= poll_finish_ns) return null;
        }
    }

    pub fn poll(self: *Receiver, io: Io, channel: tcp.Channel) !?wire.Message {
        const frame = try self.poll_frame(io, channel) orelse return null;
        return (try wire.decode_with_options(frame, self.layout, .{
            .fast_enabled = channel.fast_enabled,
        })).message;
    }

    pub fn schedule(self: *Receiver, wake_ns: ?i96) void {
        self.wake_ns = wake_ns;
        self.scheduled = true;
    }

    pub fn release(self: *Receiver) void {
        const pending = self.buffered_bytes - self.start_bytes;
        self.start_bytes += if (self.ready) self.target_bytes else pending;
        if (self.start_bytes == self.buffered_bytes) {
            self.start_bytes = 0;
            self.buffered_bytes = 0;
        }
        self.target_bytes = 4;
        self.ready = false;
    }

    pub fn frame_buffered(self: *const Receiver) bool {
        const held = if (self.ready) self.target_bytes else 0;
        const pending = self.buffer[self.start_bytes + held .. self.buffered_bytes];
        if (pending.len < 4) return false;
        return pending.len - 4 >= std.mem.readInt(u32, pending[0..4], .big);
    }

    fn buffered_frame(self: *Receiver) !?[]const u8 {
        const pending = self.buffered_bytes - self.start_bytes;
        if (self.target_bytes == 4 and pending >= 4) try self.read_header();
        if (pending < self.target_bytes) return null;
        self.ready = true;
        return self.buffer[self.start_bytes..][0..self.target_bytes];
    }

    fn compact(self: *Receiver) void {
        if (self.start_bytes == 0) return;
        const pending = self.buffered_bytes - self.start_bytes;
        std.mem.copyForwards(
            u8,
            self.buffer[0..pending],
            self.buffer[self.start_bytes..self.buffered_bytes],
        );
        self.start_bytes = 0;
        self.buffered_bytes = pending;
    }

    fn read_header(self: *Receiver) !void {
        const length = std.mem.readInt(u32, self.buffer[self.start_bytes..][0..4], .big);
        if (length > @max(2 + wire.extension_bytes_max, 1 + self.layout.bitfield_bytes_len()))
            return error.MessageTooLarge;
        if (length > self.buffer.len - 4) return error.BufferTooSmall;
        self.target_bytes = @as(usize, length) + 4;
    }

    fn finish_ns(self: *const Receiver, channel: tcp.Channel) !i96 {
        const active_ns = self.last_active_ns(channel);
        var finish = try std.math.add(
            i96,
            active_ns,
            @as(i96, self.options.timeout_ms) * 1000000,
        );
        if (self.options.deadline) |limit| finish = @min(finish, limit.raw.nanoseconds);
        if (channel.network) |network| {
            finish = @min(finish, try self.timeout_ns(network.timeout, active_ns));
            if (network.idle_timeout_ms) |idle_ms|
                finish = @min(finish, active_ns +| @as(i96, idle_ms) * 1000000);
        }
        if (channel.utp_timeout) |timeout|
            finish = @min(finish, try self.timeout_ns(timeout, active_ns));
        if (channel.utp) |transport| {
            if (transport.finish_us) |limit_us|
                finish = @min(finish, @as(i96, limit_us) * 1000);
            if (channel.utp_timeout == null) {
                if (transport.operation_finish_us) |limit_us|
                    finish = @min(finish, @as(i96, limit_us) * 1000);
            }
        }
        if (channel.utp_idle_timeout_ms) |idle_ms|
            finish = @min(finish, active_ns +| @as(i96, idle_ms) * 1000000);
        return finish;
    }

    fn last_active_ns(self: *const Receiver, channel: tcp.Channel) i96 {
        const transport = channel.utp orelse return self.last_receive_ns;
        const delivered_ns = @as(i96, transport.connection.delivery_progress_us) * 1000;
        return @max(self.last_receive_ns, delivered_ns);
    }

    fn timeout_ns(self: *const Receiver, timeout: Io.Timeout, active_ns: i96) !i96 {
        return switch (timeout) {
            .none => active_ns +| @as(i96, self.options.timeout_ms) * 1000000,
            .duration => |duration| if (duration.clock == .awake)
                active_ns +| duration.raw.nanoseconds
            else
                error.InvalidTimeout,
            .deadline => |deadline| if (deadline.clock == .awake)
                deadline.raw.nanoseconds
            else
                error.InvalidTimeout,
        };
    }
};

pub const Wake = struct {
    busy: bool,
    deadlines_ms: [2]?u64 = @splat(null),
    signaled: bool = false,
};

pub fn schedule(receiver: *?Receiver, io: Io, wake: Wake) void {
    const active = if (receiver.*) |*value| value else return;
    const current_ns = Io.Clock.awake.now(io).nanoseconds;
    if (wake.busy) return active.schedule(current_ns +| poll_ms * std.time.ns_per_ms);
    var wake_ns: ?i96 = if (wake.signaled)
        current_ns +| signal_wait_ms_max * std.time.ns_per_ms
    else
        null;
    for (wake.deadlines_ms) |deadline| {
        const deadline_ms = deadline orelse continue;
        const deadline_ns = @as(i96, deadline_ms) * std.time.ns_per_ms;
        wake_ns = if (wake_ns) |value| @min(value, deadline_ns) else deadline_ns;
    }
    active.schedule(wake_ns);
}

pub const Announcement = struct {
    cursor: usize = 0,
    next_scan_ns: i96 = 0,
    sent_last: usize = 0,

    pub fn publish(
        self: *Announcement,
        io: Io,
        channel: tcp.Channel,
        live: *const live_module.Live,
        advertised: []u8,
    ) !void {
        const count = channel.layout.piece_count;
        const length = channel.layout.bitfield_bytes_len();
        if (count > live_module.pieces_max or advertised.len != length)
            return error.InvalidBitfield;
        if (length == 0) return;
        const current_ns = Io.Clock.awake.now(io).nanoseconds;
        if (current_ns < self.next_scan_ns) return;
        self.next_scan_ns = current_ns +| poll_ms * 1000000;
        var sent: usize = 0;
        defer self.sent_last = sent;
        for (0..length) |_| {
            const index = self.cursor % length;
            const current = live.verified[index].load(.acquire);
            for (0..8) |shift| {
                const piece_index: u32 = @intCast(index * 8 + shift);
                if (piece_index >= count) break;
                const mask = @as(u8, 0x80) >> @as(u3, @intCast(shift));
                if (current & mask == 0 or advertised[index] & mask != 0) continue;
                try channel.send(.{ .have = piece_index });
                advertised[index] |= mask;
                sent += 1;
                if (sent == haves_per_turn_max - 1) {
                    self.cursor = index;
                    return;
                }
            }
            self.cursor = (index + 1) % length;
        }
    }
};

pub fn publish_piece(
    channel: tcp.Channel,
    live: *const live_module.Live,
    advertised: []u8,
    piece_index: u32,
) !void {
    if (piece_index >= channel.layout.piece_count or piece_index >= live_module.pieces_max)
        return error.InvalidPieceIndex;
    const index = piece_index / 8;
    if (index >= advertised.len) return error.InvalidBitfield;
    const mask = @as(u8, 0x80) >> @as(u3, @intCast(piece_index % 8));
    if (live.verified[index].load(.acquire) & mask == 0 or advertised[index] & mask != 0) return;
    try channel.send(.{ .have = piece_index });
    advertised[index] |= mask;
}

const TestPair = struct {
    listener: Io.net.Server = undefined,
    client: Io.net.Stream = undefined,
    remote: Io.net.Stream = undefined,
    frame: [128]u8 = undefined,
    send_frame: [128]u8 = undefined,
    layout: wire.Layout = .{
        .piece_count = 2,
        .piece_length_bytes = 3,
        .last_piece_length_bytes = 3,
    },

    fn init(self: *TestPair) !void {
        const io = testing_io;
        const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        self.listener = try address.listen(io, .{});
        errdefer self.listener.deinit(io);
        self.client = try @import("../net/tcp_deadline.zig").connect(
            io,
            self.listener.socket.address,
            .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(1) } },
        );
        errdefer self.client.close(io);
        self.remote = try self.listener.accept(io);
    }

    fn channel(self: *TestPair, sender: bool) tcp.Channel {
        return .{
            .network = .{
                .io = testing_io,
                .stream = if (sender) self.remote else self.client,
                .timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(1) } },
            },
            .frame = if (sender) &self.send_frame else &self.frame,
            .layout = self.layout,
        };
    }

    fn deinit(self: *TestPair) void {
        self.remote.close(testing_io);
        self.client.close(testing_io);
        self.listener.deinit(testing_io);
    }
};

test "seed receive: fragmented frames survive poll timeout and outgoing HAVE" {
    const io = testing_io;
    var pair: TestPair = .{};
    try pair.init();
    defer pair.deinit();
    var buffer: [64]u8 = undefined;
    var receiver = try Receiver.init(io, pair.layout, &buffer, .{ .timeout_ms = 1000 });
    const sender = pair.channel(true);
    const channel = pair.channel(false);
    try sender.write_all("\x00\x00");
    try std.testing.expect(try receiver.poll(io, channel) == null);
    try channel.send(.{ .have = 1 });
    try std.testing.expectEqual(@as(u32, 1), (try sender.receive()).have);
    try sender.write_all("\x00\x01");
    try std.testing.expect(try receiver.poll(io, channel) == null);
    try sender.write_all("\x02");
    try std.testing.expect((try receiver.poll(io, channel)).? == .interested);
    try std.testing.expectError(error.MessagePending, receiver.poll(io, channel));
    receiver.release();
    try sender.send(.{ .request = .{ .piece_index = 1, .begin_bytes = 0, .length_bytes = 3 } });
    const request = (try receiver.poll(io, channel)).?.request;
    try std.testing.expectEqual(@as(u32, 1), request.piece_index);
}

test "seed receive: coalesced frames are served from one read without losing bytes" {
    const io = testing_io;
    var pair: TestPair = .{};
    try pair.init();
    defer pair.deinit();
    var buffer: [64]u8 = undefined;
    var receiver = try Receiver.init(io, pair.layout, &buffer, .{ .timeout_ms = 1000 });
    const request: wire.Request = .{ .piece_index = 1, .begin_bytes = 0, .length_bytes = 3 };
    var encoded: [64]u8 = undefined;
    var length: usize = 0;
    for (0..3) |_| {
        length += (try wire.encode(.{ .request = request }, pair.layout, encoded[length..])).len;
    }
    length += (try wire.encode(.interested, pair.layout, encoded[length..])).len;
    try pair.channel(true).write_all(encoded[0..length]);
    try pair.channel(true).write_all(encoded[0..3]);
    var received: usize = 0;
    while (received < 4) {
        const message = try receiver.poll(io, pair.channel(false)) orelse continue;
        if (received < 3) {
            try std.testing.expectEqualDeep(request, message.request);
        } else try std.testing.expect(message == .interested);
        receiver.release();
        received += 1;
    }
    try std.testing.expect(try receiver.poll(io, pair.channel(false)) == null);
    try pair.channel(true).write_all(encoded[3..17]);
    const last = while (true) {
        if (try receiver.poll(io, pair.channel(false))) |message| break message;
    };
    try std.testing.expectEqualDeep(request, last.request);
    receiver.release();
    try std.testing.expectEqual(@as(usize, 0), receiver.buffered_bytes);
}

test "seed receive: raw frames preserve BEP52 hash messages and reject hostile lengths" {
    const io = testing_io;
    var pair: TestPair = .{};
    try pair.init();
    defer pair.deinit();
    var buffer: [128]u8 = undefined;
    var receiver = try Receiver.init(io, pair.layout, &buffer, .{ .timeout_ms = 1000 });
    var encoded: [hash_wire.header_bytes]u8 = undefined;
    const request = try hash_wire.encode(.{ .request = .{
        .root = @splat(7),
        .base_layer = 0,
        .index = 0,
        .length = 2,
        .proof_layers = 0,
    } }, &encoded);
    try pair.channel(true).write_all(request);
    const received = (try receiver.poll_frame(io, pair.channel(false))).?;
    try std.testing.expectEqualSlices(u8, request, received);
    try std.testing.expectEqual(@as(u32, 2), (try hash_wire.decode(received)).request.length);
    receiver.release();
    try pair.channel(true).write_all("\xff\xff\xff\xff");
    try std.testing.expectError(
        error.MessageTooLarge,
        receiver.poll_frame(io, pair.channel(false)),
    );
}

test "seed receive: repeated polls preserve inactivity and hard deadlines" {
    var clock_ns: i96 = 1000000000;
    var vtable = Io.failing.vtable.*;
    vtable.now = test_now;
    const io: Io = .{ .userdata = &clock_ns, .vtable = &vtable };
    var frame: [64]u8 = undefined;
    var buffer: [64]u8 = undefined;
    const channel: tcp.Channel = .{ .frame = &frame, .layout = fuzz_layout };
    var receiver = try Receiver.init(io, fuzz_layout, &buffer, .{ .timeout_ms = 65 });
    const initial_ns = receiver.last_receive_ns;
    const idle_finish_ns = initial_ns + 65000000;
    for ([_]i96{ 0, 25000000, 64999999 }) |elapsed_ns| {
        clock_ns = initial_ns + elapsed_ns;
        try std.testing.expectEqual(idle_finish_ns, try receiver.finish_ns(channel));
        try std.testing.expectError(error.NoTransport, receiver.poll(io, channel));
        try std.testing.expectEqual(initial_ns, receiver.last_receive_ns);
        try std.testing.expectEqual(@as(usize, 0), receiver.buffered_bytes);
    }
    clock_ns = idle_finish_ns;
    try std.testing.expectError(error.Timeout, receiver.poll(io, channel));
    clock_ns += 1;
    try std.testing.expectError(error.Timeout, receiver.poll(io, channel));
    try std.testing.expectEqual(initial_ns, receiver.last_receive_ns);
    const deadline: Io.Clock.Timestamp = .{
        .clock = .awake,
        .raw = .fromNanoseconds(clock_ns + 10000000),
    };
    receiver = try Receiver.init(io, fuzz_layout, &buffer, .{
        .deadline = deadline,
        .timeout_ms = 1000,
    });
    const hard_initial_ns = receiver.last_receive_ns;
    try std.testing.expectEqual(deadline.raw.nanoseconds, try receiver.finish_ns(channel));
    clock_ns = deadline.raw.nanoseconds - 1;
    try std.testing.expectError(error.NoTransport, receiver.poll(io, channel));
    try std.testing.expectEqual(hard_initial_ns, receiver.last_receive_ns);
    clock_ns = deadline.raw.nanoseconds;
    try std.testing.expectError(error.Timeout, receiver.poll(io, channel));
    clock_ns += 1;
    try std.testing.expectError(error.Timeout, receiver.poll(io, channel));
    try std.testing.expectEqual(hard_initial_ns, receiver.last_receive_ns);
    try std.testing.expectEqual(@as(usize, 0), receiver.buffered_bytes);
}

test "seed receive: acknowledged uTP upload data extends inactivity but not the hard deadline" {
    var clock_ns: i96 = 1000000000;
    var vtable = Io.failing.vtable.*;
    vtable.now = test_now;
    const io: Io = .{ .userdata = &clock_ns, .vtable = &vtable };
    var frame: [64]u8 = undefined;
    var buffer: [64]u8 = undefined;
    var stream: @import("../net/utp/stream.zig").Stream = undefined;
    stream.finish_us = null;
    stream.operation_finish_us = null;
    stream.connection.delivery_progress_us = 0;
    const channel: tcp.Channel = .{
        .frame = &frame,
        .layout = fuzz_layout,
        .utp = &stream,
        .utp_timeout = .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(65) } },
        .utp_idle_timeout_ms = 65,
    };
    var receiver = try Receiver.init(io, fuzz_layout, &buffer, .{ .timeout_ms = 65 });
    try std.testing.expectEqual(1065000000, try receiver.finish_ns(channel));
    stream.connection.delivery_progress_us = 1040000;
    try std.testing.expectEqual(1105000000, try receiver.finish_ns(channel));
    stream.finish_us = 1090000;
    try std.testing.expectEqual(1090000000, try receiver.finish_ns(channel));
}

test "seed receive: EOF truncation and invalid message errors preserve strict framing" {
    const io = testing_io;
    const layout: wire.Layout = .{
        .piece_count = 2,
        .piece_length_bytes = 3,
        .last_piece_length_bytes = 3,
    };
    var frame: [64]u8 = undefined;
    var buffer: [64]u8 = undefined;
    var writer: Io.Writer = .fixed(&frame);
    const cases = [_]struct { input: []const u8, failure: anyerror }{
        .{ .input = "", .failure = error.EndOfStream },
        .{ .input = "\x00\x00", .failure = error.TruncatedFrame },
        .{ .input = "\x00\x00\x00\x01", .failure = error.TruncatedFrame },
        .{ .input = "\x00\x00\x00\x01\xff", .failure = error.UnsupportedMessage },
        .{ .input = "\x00\x00\x00\x40", .failure = error.BufferTooSmall },
    };
    for (cases) |case| {
        var reader: Io.Reader = .fixed(case.input);
        const channel: tcp.Channel = .{
            .reader = &reader,
            .writer = &writer,
            .frame = &frame,
            .layout = layout,
        };
        var receiver = try Receiver.init(io, layout, &buffer, .{ .timeout_ms = 100 });
        try std.testing.expectError(case.failure, receiver.poll(io, channel));
    }
    try std.testing.expectError(error.InvalidTimeout, Receiver.init(io, layout, &buffer, .{
        .timeout_ms = 0,
    }));
    try std.testing.expectError(error.InvalidTimeout, Receiver.init(io, layout, &buffer, .{
        .timeout_ms = 60001,
    }));
}

fn test_now(context: ?*anyopaque, _: Io.Clock) Io.Timestamp {
    const clock_ns: *i96 = @ptrCast(@alignCast(context.?));
    return .fromNanoseconds(clock_ns.*);
}

fn count_haves(bytes: []const u8, layout: wire.Layout, seen: []u8) !usize {
    var count: usize = 0;
    var offset: usize = 0;
    while (offset < bytes.len) {
        const decoded = try wire.decode(bytes[offset..], layout);
        const index = decoded.message.have;
        const mask = @as(u8, 0x80) >> @as(u3, @intCast(index % 8));
        try std.testing.expect(seen[index / 8] & mask == 0);
        seen[index / 8] |= mask;
        offset += decoded.consumed_bytes;
        count += 1;
    }
    return count;
}

test "seed receive: HAVE turns reserve one targeted announcement and never duplicate" {
    var live: live_module.Live = .{};
    for (0..65) |index| try live.mark_verified(@intCast(index));
    const layout: wire.Layout = .{
        .piece_count = 65,
        .piece_length_bytes = 1,
        .last_piece_length_bytes = 1,
    };
    var output: [1024]u8 = undefined;
    var frame: [128]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    const channel: tcp.Channel = .{ .writer = &writer, .frame = &frame, .layout = layout };
    var advertised: [9]u8 = @splat(0);
    var seen: [9]u8 = @splat(0);
    var announcement: Announcement = .{};
    var clock_ns: i96 = 0;
    var vtable = Io.failing.vtable.*;
    vtable.now = test_now;
    const io: Io = .{ .userdata = &clock_ns, .vtable = &vtable };
    try announcement.publish(io, channel, &live, &advertised);
    try std.testing.expectEqual(@as(usize, 63 * 9), writer.end);
    try publish_piece(channel, &live, &advertised, 64);
    try std.testing.expectEqual(@as(usize, 64), try count_haves(writer.buffered(), layout, &seen));
    writer = .fixed(&output);
    try announcement.publish(io, channel, &live, &advertised);
    try std.testing.expectEqual(@as(usize, 0), writer.end);
    clock_ns += poll_ms * 1000000;
    try announcement.publish(io, channel, &live, &advertised);
    try std.testing.expectEqual(@as(usize, 1), try count_haves(writer.buffered(), layout, &seen));
    writer = .fixed(&output);
    try announcement.publish(io, channel, &live, &advertised);
    try std.testing.expectEqual(@as(usize, 0), writer.end);
    try std.testing.expectEqualSlices(u8, &advertised, &seen);
    try std.testing.expectEqual(@as(u8, 0x80), advertised[8]);
}

test "seed receive: failed HAVE transmission never admits its piece" {
    var live: live_module.Live = .{};
    try live.mark_verified(0);
    var output: [0]u8 = .{};
    var frame: [32]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    const channel: tcp.Channel = .{
        .writer = &writer,
        .frame = &frame,
        .layout = .{ .piece_count = 1, .piece_length_bytes = 1, .last_piece_length_bytes = 1 },
    };
    var advertised: [1]u8 = @splat(0);
    var announcement: Announcement = .{};
    if (announcement.publish(testing_io, channel, &live, &advertised)) |_| {
        return error.TestExpectedWriteFailure;
    } else |_| {}
    try std.testing.expectEqual(@as(u8, 0), advertised[0]);
    if (publish_piece(channel, &live, &advertised, 0)) |_| {
        return error.TestExpectedWriteFailure;
    } else |_| {}
    try std.testing.expectEqual(@as(u8, 0), advertised[0]);
    try std.testing.expectError(
        error.InvalidPieceIndex,
        publish_piece(channel, &live, &advertised, 1),
    );
}

const FragmentReader = struct {
    reader: Io.Reader = .{
        .vtable = &.{ .stream = stream, .readVec = read },
        .buffer = &.{},
        .seek = 0,
        .end = 0,
    },
    input: []const u8,
    chunk_bytes: usize,
    clock_ns: *i96,
    step_ns: i96,
    offset: usize = 0,

    fn read(reader: *Io.Reader, data: [][]u8) Io.Reader.Error!usize {
        const self: *FragmentReader = @alignCast(@fieldParentPtr("reader", reader));
        if (data.len == 0) return error.ReadFailed;
        const length = @min(data[0].len, self.chunk_bytes, self.input.len - self.offset);
        if (length == 0) return error.EndOfStream;
        @memcpy(data[0][0..length], self.input[self.offset..][0..length]);
        self.offset += length;
        self.clock_ns.* += self.step_ns;
        return length;
    }

    fn stream(_: *Io.Reader, _: *Io.Writer, _: Io.Limit) Io.Reader.StreamError!usize {
        return error.ReadFailed;
    }
};

const fuzz_layout: wire.Layout = .{
    .piece_count = 2,
    .piece_length_bytes = 3,
    .last_piece_length_bytes = 3,
};

fn fuzz_input(smith: *std.testing.Smith, mode: usize, output: *[64]u8) ![]const u8 {
    var length: usize = 0;
    switch (mode) {
        0 => {
            length = smith.index(output.len + 1);
            for (output[0..length]) |*byte| byte.* = smith.value(u8);
        },
        1 => length = (try wire.encode(.interested, fuzz_layout, output)).len,
        2 => length = (try wire.encode(.{ .have = 1 }, fuzz_layout, output)).len,
        3 => length = (try wire.encode(.{ .request = .{
            .piece_index = 1,
            .begin_bytes = 0,
            .length_bytes = 3,
        } }, fuzz_layout, output)).len,
        4 => {
            @memset(output, 0);
            std.mem.writeInt(u32, output[0..4], 60, .big);
            output[4] = 20;
            output[5] = 1;
            length = output.len;
        },
        5 => {
            @memset(output[0..4], 0xff);
            length = 4;
        },
        6 => {
            @memset(output[0..4], 0);
            length = smith.index(4);
        },
        7 => length = (try hash_wire.encode(.{ .request = .{
            .root = @splat(9),
            .base_layer = 0,
            .index = 0,
            .length = 2,
            .proof_layers = 0,
        } }, output)).len,
        else => return error.InvalidTestMode,
    }
    if (length > 0 and smith.value(bool)) output[smith.index(length)] ^= smith.value(u8);
    return output[0..length];
}

fn fuzz_frame(input: []const u8, smith: *std.testing.Smith) !void {
    var clock_ns: i96 = 0;
    var vtable = Io.failing.vtable.*;
    vtable.now = test_now;
    const io: Io = .{ .userdata = &clock_ns, .vtable = &vtable };
    var source: FragmentReader = .{
        .input = input,
        .chunk_bytes = smith.index(input.len + 1),
        .clock_ns = &clock_ns,
        .step_ns = @as(i96, smith.index(27)) * 1000000,
    };
    var frame: [64]u8 = undefined;
    var buffer: [64]u8 = undefined;
    const channel: tcp.Channel = .{
        .reader = &source.reader,
        .frame = &frame,
        .layout = fuzz_layout,
    };
    var receiver = try Receiver.init(io, fuzz_layout, &buffer, .{
        .timeout_ms = 1000,
        .deadline = .{ .clock = .awake, .raw = .fromNanoseconds(100000000) },
    });
    if (smith.value(bool)) clock_ns = 100000000;
    for (0..65) |_| {
        const received = receiver.poll_frame(io, channel) catch |err| {
            try std.testing.expect(err == error.EndOfStream or err == error.TruncatedFrame or
                err == error.Timeout or err == error.MessageTooLarge or
                err == error.BufferTooSmall);
            if (err == error.Timeout) try std.testing.expect(clock_ns >= 100000000);
            return;
        };
        try std.testing.expect(receiver.buffered_bytes <= buffer.len);
        try std.testing.expect(receiver.target_bytes <= buffer.len);
        if (received) |bytes| {
            const length: usize = std.mem.readInt(u32, bytes[0..4], .big);
            try std.testing.expectEqual(length + 4, bytes.len);
            try std.testing.expectEqualSlices(u8, input[0..bytes.len], bytes);
            try std.testing.expectError(error.MessagePending, receiver.poll_frame(io, channel));
            receiver.release();
            const pending = receiver.buffered_bytes - receiver.start_bytes;
            try std.testing.expect(pending <= input.len - bytes.len);
            try std.testing.expectEqualSlices(
                u8,
                input[bytes.len..][0..pending],
                buffer[receiver.start_bytes..receiver.buffered_bytes],
            );
            try std.testing.expectEqual(@as(usize, 4), receiver.target_bytes);
            try std.testing.expect(!receiver.ready);
            return;
        }
    }
    return error.TestFramingDidNotProgress;
}

fn fuzz_receive(_: void, smith: *std.testing.Smith) !void {
    var input: [64]u8 = undefined;
    for (0..8) |mode| try fuzz_frame(try fuzz_input(smith, mode, &input), smith);
}

test "seed receive: fuzz bounded incremental raw framing" {
    try std.testing.fuzz({}, fuzz_receive, .{});
}
