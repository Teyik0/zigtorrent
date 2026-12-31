const std = @import("std");
const Io = std.Io;

pub const Kind = enum { socks5, http_connect };
pub const tunnel_bytes_max = 4096;
const connect_established = "HTTP/1.1 200 Connection established\r\n\r\n";

const poll_timeout: Io.Timeout = .{ .duration = .{
    .clock = .awake,
    .raw = .fromMilliseconds(20),
} };

pub const Relay = struct {
    server: Io.net.Server,
    kind: Kind,
    username: []const u8 = "",
    password: []const u8 = "",
    tunnels: std.atomic.Value(u32) = .init(0),
    tunnels_max: ?u32 = null,
    target: ?Io.net.IpAddress = null,
    hostname: [255]u8 = undefined,
    hostname_len: u8 = 0,

    pub fn init(io: Io, kind: Kind) !Relay {
        const server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
        return .{ .server = server, .kind = kind };
    }

    pub fn deinit(self: *Relay, io: Io) void {
        self.server.deinit(io);
    }

    pub fn address(self: *const Relay) Io.net.IpAddress {
        return self.server.socket.address;
    }

    pub fn requested_hostname(self: *const Relay) []const u8 {
        return self.hostname[0..self.hostname_len];
    }

    fn named(self: *Relay, name: []const u8, port: u16) !Io.net.IpAddress {
        if (name.len == 0 or name.len > self.hostname.len) return error.InvalidRequest;
        @memcpy(self.hostname[0..name.len], name);
        self.hostname_len = @intCast(name.len);
        if (!std.ascii.eqlIgnoreCase(name, "localhost")) return error.UnknownHostName;
        return .{ .ip4 = .loopback(port) };
    }

    pub fn run(self: *Relay, io: Io) !void {
        while (true) {
            const client = try self.server.accept(io);
            defer client.close(io);
            const target = self.negotiate(io, client) catch |err| switch (err) {
                error.Canceled => return error.Canceled,
                else => continue,
            };
            self.target = target;
            const upstream = target.connect(io, .{ .mode = .stream, .protocol = .tcp }) catch |err|
                switch (err) {
                    error.Canceled => return error.Canceled,
                    else => continue,
                };
            defer upstream.close(io);
            _ = self.tunnels.fetchAdd(1, .acq_rel);
            try self.reply_success(io, client);
            try splice(io, client, upstream);
            if (self.tunnels_max) |limit| if (self.tunnels.load(.acquire) >= limit) return;
        }
    }

    fn negotiate(self: *Relay, io: Io, client: Io.net.Stream) !Io.net.IpAddress {
        return switch (self.kind) {
            .socks5 => self.negotiate_socks5(io, client),
            .http_connect => self.negotiate_connect(io, client),
        };
    }

    fn negotiate_socks5(self: *Relay, io: Io, client: Io.net.Stream) !Io.net.IpAddress {
        var bytes: [512]u8 = undefined;
        try read_exact(io, client, bytes[0..3]);
        if (bytes[0] != 5 or bytes[1] != 1) return error.InvalidGreeting;
        const authenticated = self.username.len != 0;
        if (bytes[2] != @as(u8, if (authenticated) 2 else 0)) return error.InvalidGreeting;
        try write_all(io, client, &.{ 5, bytes[2] });
        if (authenticated) try self.authenticate(io, client);
        try read_exact(io, client, bytes[0..4]);
        if (bytes[0] != 5 or bytes[1] != 1) return error.InvalidRequest;
        if (bytes[3] == 3) {
            try read_exact(io, client, bytes[0..1]);
            const length: usize = bytes[0];
            try read_exact(io, client, bytes[0 .. length + 2]);
            const port = std.mem.readInt(u16, bytes[length..][0..2], .big);
            return self.named(bytes[0..length], port);
        }
        if (bytes[3] != 1) return error.InvalidRequest;
        try read_exact(io, client, bytes[0..6]);
        return .{ .ip4 = .{
            .bytes = bytes[0..4].*,
            .port = std.mem.readInt(u16, bytes[4..6], .big),
        } };
    }

    fn authenticate(self: *Relay, io: Io, client: Io.net.Stream) !void {
        var bytes: [256]u8 = undefined;
        try read_exact(io, client, bytes[0..2]);
        const user_len = bytes[1];
        try read_exact(io, client, bytes[0 .. @as(usize, user_len) + 1]);
        const user_ok = std.mem.eql(u8, bytes[0..user_len], self.username);
        const pass_len = bytes[user_len];
        try read_exact(io, client, bytes[0..pass_len]);
        const pass_ok = std.mem.eql(u8, bytes[0..pass_len], self.password);
        try write_all(io, client, &.{ 1, if (user_ok and pass_ok) 0 else 1 });
        if (!user_ok or !pass_ok) return error.AuthenticationRejected;
    }

    fn reply_success(self: *Relay, io: Io, client: Io.net.Stream) !void {
        switch (self.kind) {
            .socks5 => try write_all(io, client, &.{ 5, 0, 0, 1, 127, 0, 0, 1, 0x1a, 0xe1 }),
            .http_connect => try write_all(io, client, connect_established),
        }
    }

    fn negotiate_connect(self: *Relay, io: Io, client: Io.net.Stream) !Io.net.IpAddress {
        const authority = try read_connect(io, client);
        return Io.net.IpAddress.parseLiteral(authority.bytes[0..authority.len]) catch {
            const text = authority.bytes[0..authority.len];
            const colon = std.mem.lastIndexOfScalar(u8, text, ':') orelse
                return error.InvalidRequest;
            const port = std.fmt.parseInt(u16, text[colon + 1 ..], 10) catch
                return error.InvalidRequest;
            return self.named(text[0..colon], port);
        };
    }
};

const Authority = struct { bytes: [256]u8, len: usize };

fn read_connect(io: Io, client: Io.net.Stream) !Authority {
    var bytes: [1024]u8 = undefined;
    var length: usize = 0;
    while (length < bytes.len) {
        try read_exact(io, client, bytes[length..][0..1]);
        length += 1;
        if (length >= 4 and std.mem.eql(u8, bytes[length - 4 .. length], "\r\n\r\n")) break;
    } else return error.HeaderTooLarge;
    const prefix = "CONNECT ";
    if (!std.mem.startsWith(u8, bytes[0..length], prefix)) return error.InvalidRequest;
    const end = std.mem.indexOfScalarPos(u8, bytes[0..length], prefix.len, ' ') orelse
        return error.InvalidRequest;
    const text = bytes[prefix.len..end];
    var result: Authority = .{ .bytes = undefined, .len = text.len };
    if (text.len > result.bytes.len) return error.InvalidRequest;
    @memcpy(result.bytes[0..text.len], text);
    return result;
}

fn splice(io: Io, client: Io.net.Stream, upstream: Io.net.Stream) !void {
    var done: std.atomic.Value(bool) = .init(false);
    var forward = try io.concurrent(pump, .{ io, client, upstream, &done });
    const returned = pump(io, upstream, client, &done);
    done.store(true, .release);
    const protection = io.swapCancelProtection(.blocked);
    forward.await(io) catch {};
    _ = io.swapCancelProtection(protection);
    returned catch |err| if (err == error.Canceled) return error.Canceled;
}

fn pump(
    io: Io,
    source: Io.net.Stream,
    sink: Io.net.Stream,
    done: *std.atomic.Value(bool),
) !void {
    defer done.store(true, .release);
    var bytes: [tunnel_bytes_max]u8 = undefined;
    while (!done.load(.acquire)) {
        var slices = [_][]u8{&bytes};
        const result = io.operateTimeout(.{ .net_read = .{
            .socket_handle = source.socket.handle,
            .data = &slices,
        } }, poll_timeout) catch |err| switch (err) {
            error.Timeout => continue,
            else => return err,
        };
        const received = try result.net_read;
        if (received.data_len == 0) return;
        try write_all(io, sink, bytes[0..received.data_len]);
    }
}

fn read_exact(io: Io, stream: Io.net.Stream, bytes: []u8) !void {
    var offset: usize = 0;
    while (offset < bytes.len) {
        var slices = [_][]u8{bytes[offset..]};
        const result = try io.operateTimeout(.{ .net_read = .{
            .socket_handle = stream.socket.handle,
            .data = &slices,
        } }, .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(5) } });
        const count = (try result.net_read).data_len;
        if (count == 0) return error.EndOfStream;
        offset += count;
    }
}

fn write_all(io: Io, stream: Io.net.Stream, bytes: []const u8) !void {
    var offset: usize = 0;
    while (offset < bytes.len) {
        const result = try io.operateTimeout(.{ .net_write = .{
            .socket_handle = stream.socket.handle,
            .data = &.{bytes[offset..]},
        } }, .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(5) } });
        const count = try result.net_write;
        if (count == 0) return error.EndOfStream;
        offset += count;
    }
}

test "test relay: cancelation ends a relay blocked on a silent client or an open tunnel" {
    const io = @import("../../io/testing.zig").io();
    for ([_]bool{ false, true }) |tunneled| {
        const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        var upstream = try local.listen(io, .{});
        defer upstream.deinit(io);
        var relay = try Relay.init(io, .http_connect);
        defer relay.deinit(io);
        var task = try io.concurrent(Relay.run, .{ &relay, io });
        defer task.cancel(io) catch {};
        const client = try relay.address().connect(io, .{ .mode = .stream, .protocol = .tcp });
        defer client.close(io);
        if (tunneled) {
            var request: [64]u8 = undefined;
            try write_all(io, client, try std.fmt.bufPrint(&request, "CONNECT {f} \r\n\r\n", .{
                upstream.socket.address,
            }));
            var response: [connect_established.len]u8 = undefined;
            try read_exact(io, client, &response);
        }
        try io.sleep(.fromMilliseconds(50), .awake);
        try std.testing.expectError(error.Canceled, task.cancel(io));
    }
}
