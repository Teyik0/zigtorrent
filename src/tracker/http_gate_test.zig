const std = @import("std");
const Io = std.Io;
const script = @import("download_lifecycle_test.zig");
const tcp_deadline = @import("../net/tcp_deadline.zig");
const http_gate = @import("http_gate.zig");
const reputation = @import("reputation.zig");

pub const torrents_count = 300;
const body_plain = "d8:intervali1800e5:peers0:e";
const reply_plain = std.fmt.comptimePrint(
    "HTTP/1.1 200 OK\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}",
    .{ body_plain.len, body_plain },
);
const accept_timeout_ms = 60_000;

fn now_ms(io: Io) i64 {
    return Io.Clock.awake.now(io).toMilliseconds();
}

pub fn mark_silent(gate: *http_gate.Gate, io: Io, url: []const u8) !void {
    const tracker = reputation.of_text(url) orelse return error.InvalidTrackerUrl;
    for (0..2) |_| gate.settle(io, .{
        .tracker = tracker,
        .start_ms = now_ms(io),
        .outcome = .unanswered,
    });
    try std.testing.expect(gate.silent(io, tracker));
}

fn timeout_ms(ms: i64) Io.Timeout {
    return .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(ms) } };
}

fn number_after(text: []const u8, name: []const u8) ?usize {
    const start = (std.mem.indexOf(u8, text, name) orelse return null) + name.len;
    const end = std.mem.indexOfNonePos(u8, text, start, "0123456789") orelse text.len;
    return std.fmt.parseInt(usize, text[start..end], 10) catch null;
}

pub const LiveTracker = struct {
    server: Io.net.Server,
    delay_ms: i64 = 0,
    arrivals: [torrents_count]std.atomic.Value(i64) = @splat(.init(0)),

    pub fn init(io: Io) !LiveTracker {
        const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        const server = try loopback.listen(io, .{ .kernel_backlog = 512 });
        return .{ .server = server };
    }

    pub fn deinit(self: *LiveTracker, io: Io) void {
        self.server.deinit(io);
    }

    pub fn url(self: *const LiveTracker, output: []u8) ![]const u8 {
        return std.fmt.bufPrint(output, "http://{f}/announce", .{self.server.socket.address});
    }

    pub fn serve(self: *LiveTracker, io: Io) !void {
        while (true) {
            const stream = try tcp_deadline.accept(
                io,
                &self.server,
                timeout_ms(accept_timeout_ms),
            );
            self.handle(io, stream) catch {};
        }
    }

    fn handle(self: *LiveTracker, io: Io, stream: Io.net.Stream) !void {
        defer stream.close(io);
        var bytes: [2048]u8 = undefined;
        const length = try script.read_head(io, stream, &bytes);
        const uploaded = number_after(bytes[0..length], "uploaded=") orelse
            return error.TestUnexpectedResult;
        if (uploaded >= torrents_count) return error.TestUnexpectedResult;
        self.arrivals[uploaded].store(now_ms(io), .release);
        if (self.delay_ms > 0) try io.sleep(.fromMilliseconds(self.delay_ms), .awake);
        try script.write_all(io, stream, reply_plain);
    }
};

pub fn serve_live(tracker: *LiveTracker, io: Io) anyerror!void {
    return tracker.serve(io);
}

pub const LiveUdpTracker = struct {
    socket: Io.net.Socket,
    silent: bool = false,
    delay_ms: i64 = 0,
    connects: std.atomic.Value(u32) = .init(0),
    announces: std.atomic.Value(u32) = .init(0),

    pub fn init(io: Io) !LiveUdpTracker {
        const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        return .{ .socket = try loopback.bind(io, .{ .mode = .dgram, .protocol = .udp }) };
    }

    pub fn deinit(self: *LiveUdpTracker, io: Io) void {
        self.socket.close(io);
    }

    pub fn url(self: *const LiveUdpTracker, output: []u8) ![]const u8 {
        return std.fmt.bufPrint(output, "udp://{f}/announce", .{self.socket.address});
    }

    pub fn serve(self: *LiveUdpTracker, io: Io) anyerror!void {
        while (true) {
            var bytes: [512]u8 = undefined;
            const received = try self.socket.receiveTimeout(io, &bytes, .none);
            if (received.data.len < 16) continue;
            const announced = received.data[11] == 1;
            const counter = if (announced) &self.announces else &self.connects;
            _ = counter.fetchAdd(1, .acq_rel);
            if (self.silent) continue;
            if (announced and self.delay_ms > 0)
                try io.sleep(.fromMilliseconds(self.delay_ms), .awake);
            var answer: [26]u8 = @splat(0);
            answer[0..4].* = received.data[8..12].*;
            answer[4..8].* = received.data[12..16].*;
            if (announced) std.mem.writeInt(u32, answer[8..12], 1800, .big);
            answer[20..26].* = .{ 127, 0, 0, 1, 27, 189 };
            const length: usize = if (announced) answer.len else 16;
            try self.socket.send(io, &received.from, answer[0..length]);
        }
    }
};
