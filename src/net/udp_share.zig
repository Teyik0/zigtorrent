const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const Io = std.Io;

pub const datagram_bytes_max = 1501;
pub const datagrams_max = 32;
pub const bencode_lead_byte = 'd';

pub const Received = struct { source: Io.net.IpAddress, bytes: []const u8, trunc: bool };

pub const Sink = struct {
    context: *anyopaque,
    deliver: *const fn (
        context: *anyopaque,
        io: Io,
        source: Io.net.IpAddress,
        bytes: []const u8,
        trunc: bool,
    ) void,

    pub fn claims(bytes: []const u8) bool {
        return bytes.len != 0 and bytes[0] == bencode_lead_byte;
    }
};

pub const Snapshot = struct {
    delivered: u64 = 0,
    dropped: u64 = 0,
    queued: u16 = 0,
    attached: bool = false,
    consuming: bool = false,
};

const Entry = struct {
    source: Io.net.IpAddress,
    length: u16,
    trunc: bool,
    bytes: [datagram_bytes_max]u8,
};

pub const Channel = struct {
    mutex: Io.Mutex = .init,
    ready: Io.Condition = .init,
    socket: ?Io.net.Socket = null,
    consumers: u8 = 0,
    head: u16 = 0,
    len: u16 = 0,
    delivered: u64 = 0,
    dropped: u64 = 0,
    entries: [datagrams_max]Entry = undefined,

    pub fn sink(self: *Channel) Sink {
        return .{ .context = self, .deliver = deliver };
    }

    pub fn attach(self: *Channel, io: Io, socket: Io.net.Socket) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.socket = socket;
        self.head = 0;
        self.len = 0;
    }

    pub fn detach(self: *Channel, io: Io) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.socket = null;
        self.head = 0;
        self.len = 0;
        self.ready.broadcast(io);
    }

    pub fn attached_socket(self: *Channel, io: Io) !Io.net.Socket {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return self.socket orelse error.SharedSocketUnavailable;
    }

    pub fn begin_consuming(self: *Channel, io: Io) !Io.net.Socket {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const socket = self.socket orelse return error.SharedSocketUnavailable;
        if (self.consumers == 2) return error.SharedSocketBusy;
        self.consumers += 1;
        return socket;
    }

    pub fn end_consuming(self: *Channel, io: Io) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        std.debug.assert(self.consumers != 0);
        self.consumers -= 1;
        if (self.consumers == 0) {
            self.head = 0;
            self.len = 0;
        }
    }

    pub fn snapshot(self: *Channel, io: Io) Snapshot {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return .{
            .delivered = self.delivered,
            .dropped = self.dropped,
            .queued = self.len,
            .attached = self.socket != null,
            .consuming = self.consumers != 0,
        };
    }

    pub fn push(
        self: *Channel,
        io: Io,
        source: Io.net.IpAddress,
        bytes: []const u8,
        trunc: bool,
    ) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.socket == null or self.consumers == 0 or self.len == datagrams_max) {
            self.dropped +|= 1;
            return;
        }
        const length = @min(bytes.len, datagram_bytes_max);
        const entry = &self.entries[(self.head + self.len) % datagrams_max];
        entry.source = source;
        entry.length = @intCast(length);
        entry.trunc = trunc or length < bytes.len;
        @memcpy(entry.bytes[0..length], bytes[0..length]);
        self.len += 1;
        self.delivered +|= 1;
        self.ready.signal(io);
    }

    pub fn receive(
        self: *Channel,
        io: Io,
        output: []u8,
        timeout: Io.Timeout,
    ) (Io.Cancelable || error{ Timeout, SharedSocketUnavailable })!Received {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        const limit = timeout.toDeadline(io);
        while (self.len == 0) {
            if (self.socket == null) return error.SharedSocketUnavailable;
            try self.ready.waitTimeout(io, &self.mutex, limit);
        }
        const entry = &self.entries[self.head];
        self.head = (self.head + 1) % datagrams_max;
        self.len -= 1;
        const length = @min(entry.length, output.len);
        @memcpy(output[0..length], entry.bytes[0..length]);
        return .{
            .source = entry.source,
            .bytes = output[0..length],
            .trunc = entry.trunc or length < entry.length,
        };
    }

    fn deliver(
        context: *anyopaque,
        io: Io,
        source: Io.net.IpAddress,
        bytes: []const u8,
        trunc: bool,
    ) void {
        const self: *Channel = @ptrCast(@alignCast(context));
        self.push(io, source, bytes, trunc);
    }
};

const test_socket_address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };

fn after_ms(milliseconds: i64) Io.Timeout {
    return .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(milliseconds) } };
}

fn test_socket(io: Io) !Io.net.Socket {
    return test_socket_address.bind(io, .{ .mode = .dgram, .protocol = .udp });
}

test "udp share: bencode lead byte selects DHT datagrams and uTP headers do not" {
    try std.testing.expect(Sink.claims("d1:ad2:id20:aaaaaaaaaaaaaaaaaaaae1:q4:ping1:t2:aa1:y1:qe"));
    for ([_]u8{ 0x01, 0x11, 0x21, 0x31, 0x41 }) |lead| {
        const header = [_]u8{ lead, 0, 0, 0 };
        try std.testing.expect(!Sink.claims(&header));
    }
    try std.testing.expect(!Sink.claims(""));
}

test "udp share: datagrams queue in order, drop when full and need a consumer" {
    const io = testing_io;
    const channel = try std.testing.allocator.create(Channel);
    defer std.testing.allocator.destroy(channel);
    in_place.assign_defaults(Channel, channel);
    const socket = try test_socket(io);
    defer socket.close(io);
    const source: Io.net.IpAddress = .{ .ip4 = .loopback(7) };
    channel.push(io, source, "d1:xe", false);
    try std.testing.expectEqual(@as(u64, 1), channel.snapshot(io).dropped);
    channel.attach(io, socket);
    channel.push(io, source, "d1:xe", false);
    try std.testing.expectEqual(@as(u64, 2), channel.snapshot(io).dropped);
    _ = try channel.begin_consuming(io);
    for (0..datagrams_max + 3) |index| {
        var bytes: [4]u8 = .{ 'd', @intCast(index), 'e', 0 };
        channel.push(io, source, &bytes, false);
    }
    const counted = channel.snapshot(io);
    try std.testing.expectEqual(@as(u16, datagrams_max), counted.queued);
    try std.testing.expectEqual(@as(u64, 5), counted.dropped);
    var output: [8]u8 = undefined;
    const first = try channel.receive(io, &output, .none);
    try std.testing.expectEqual(@as(u8, 0), first.bytes[1]);
    try std.testing.expectEqual(@as(u16, 7), first.source.getPort());
    const second = try channel.receive(io, &output, .none);
    try std.testing.expectEqual(@as(u8, 1), second.bytes[1]);
    channel.end_consuming(io);
    try std.testing.expectEqual(@as(u16, 0), channel.snapshot(io).queued);
}

test "udp share: receive times out, truncates into small buffers and fails when detached" {
    const io = testing_io;
    const channel = try std.testing.allocator.create(Channel);
    defer std.testing.allocator.destroy(channel);
    in_place.assign_defaults(Channel, channel);
    const socket = try test_socket(io);
    defer socket.close(io);
    var output: [2]u8 = undefined;
    try std.testing.expectError(
        error.SharedSocketUnavailable,
        channel.receive(io, &output, after_ms(1)),
    );
    channel.attach(io, socket);
    _ = try channel.begin_consuming(io);
    defer channel.end_consuming(io);
    try std.testing.expectError(
        error.Timeout,
        channel.receive(io, &output, after_ms(5)),
    );
    channel.push(io, .{ .ip4 = .loopback(9) }, "d3:abce", false);
    const truncated = try channel.receive(io, &output, .none);
    try std.testing.expect(truncated.trunc);
    try std.testing.expectEqualStrings("d3", truncated.bytes);
    var oversized: [datagram_bytes_max + 10]u8 = @splat('d');
    channel.push(io, .{ .ip4 = .loopback(9) }, &oversized, false);
    var large: [datagram_bytes_max]u8 = undefined;
    try std.testing.expect((try channel.receive(io, &large, .none)).trunc);
    channel.detach(io);
    try std.testing.expectError(error.SharedSocketUnavailable, channel.receive(io, &output, .none));
}
