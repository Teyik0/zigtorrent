const std = @import("std");
const testing_io = @import("io_testing").io();
const Io = std.Io;
const context = @import("context.zig");
const process = @import("process.zig");
const network = @import("network.zig");

const Mode = enum { drop_ack, drop_two_acks, repeat_fin };

const Relay = struct {
    mode: Mode,
    socket: Io.net.Socket,
    upstream: Io.net.IpAddress,
    client: ?Io.net.IpAddress = null,
    server_fin: ?u16 = null,
    client_fin_seen: bool = false,
    pending_fin: bool = false,
    dropped: usize = 0,
    server_fins: usize = 0,
    client_states: usize = 0,
    forwarded: usize = 0,
    replayed: usize = 0,
    fin_bytes: [2048]u8 = undefined,
    fin_len: usize = 0,

    fn serve(self: *Relay) !void {
        const io = testing_io;
        const timeout = network.deadline(io, 8000);
        const finish_ms = Io.Clock.awake.now(io).toMilliseconds() + 8000;
        var bytes: [2048]u8 = undefined;
        for (0..1024) |_| {
            if (Io.Clock.awake.now(io).toMilliseconds() >= finish_ms) return error.Timeout;
            const packet = (try self.receive(&bytes, timeout)) orelse continue;
            const from_server = self.upstream.eql(&packet.from);
            if (from_server) {
                if (packet.data.len >= 20 and bytes[0] == 0x11) {
                    self.server_fin = std.mem.readInt(u16, bytes[16..18], .big);
                    self.server_fins += 1;
                    @memcpy(self.fin_bytes[0..packet.data.len], packet.data);
                    self.fin_len = packet.data.len;
                    if (!self.client_fin_seen) {
                        self.pending_fin = true;
                        continue;
                    }
                }
                const client = self.client orelse return error.UnexpectedServer;
                try self.socket.sendTimeout(io, &client, packet.data, timeout);
            } else {
                if (self.client) |client| {
                    try std.testing.expect(client.eql(&packet.from));
                } else self.client = packet.from;
                try self.observe_client_fin(packet, timeout);
                if (packet.data.len >= 20 and bytes[0] == 0x21) {
                    if (self.server_fin) |sequence| {
                        if (std.mem.readInt(u16, bytes[18..20], .big) == sequence) {
                            self.client_states += 1;
                            const drop_max: usize = switch (self.mode) {
                                .drop_ack => 1,
                                .drop_two_acks => 2,
                                .repeat_fin => 0,
                            };
                            if (self.dropped < drop_max) {
                                self.dropped += 1;
                                continue;
                            }
                        }
                    }
                }
                try self.socket.sendTimeout(io, &self.upstream, packet.data, timeout);
            }
            self.forwarded += 1;
        }
        return error.RelayPacketLimit;
    }

    fn observe_client_fin(self: *Relay, packet: Io.net.IncomingMessage, timeout: Io.Timeout) !void {
        if (packet.data.len < 20 or packet.data[0] != 0x11) return;
        self.client_fin_seen = true;
        if (self.pending_fin) {
            try self.socket.sendTimeout(
                testing_io,
                &packet.from,
                self.fin_bytes[0..self.fin_len],
                timeout,
            );
            self.pending_fin = false;
            self.forwarded += 1;
        }
    }

    fn receive(self: *Relay, bytes: []u8, timeout: Io.Timeout) !?Io.net.IncomingMessage {
        const io = testing_io;
        const bounded = if (self.mode == .repeat_fin) network.deadline(io, 20) else timeout;
        return self.socket.receiveTimeout(io, bytes, bounded) catch |err| {
            if (err == error.PortUnreachable or err == error.ConnectionRefused) return null;
            if (err != error.Timeout or self.mode != .repeat_fin) return err;
            if (self.client_fin_seen and self.fin_len != 0) {
                const client = self.client orelse return error.MissingClient;
                try self.socket.sendTimeout(io, &client, self.fin_bytes[0..self.fin_len], timeout);
                self.replayed += 1;
            }
            return null;
        };
    }
};

fn report(proxy: *const Relay) void {
    std.debug.print("uTP close: FINs={d} final_STATEs={d} dropped={d} forwarded={d} replayed={d}\n", .{
        proxy.server_fins, proxy.client_states, proxy.dropped, proxy.forwarded, proxy.replayed,
    });
}

fn run(mode: Mode) !void {
    const io = testing_io;
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    try state.write("data", &state.data.data);
    var seeder = try state.spawn(&.{ "seed-utp", "data.torrent", "127.0.0.1:0", "data", "7000" });
    defer seeder.kill(io);
    var ready: [128]u8 = undefined;
    const upstream = try context.ready(&seeder, &ready);
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var proxy: Relay = .{
        .mode = mode,
        .socket = try local.bind(io, .{ .mode = .dgram, .protocol = .udp }),
        .upstream = upstream,
    };
    defer proxy.socket.close(io);
    var worker = try io.concurrent(Relay.serve, .{&proxy});
    errdefer report(&proxy);
    defer _ = worker.cancel(io) catch {};
    var endpoint: [64]u8 = undefined;
    const before_ms = Io.Clock.awake.now(io).toMilliseconds();
    const downloaded = try state.invoke(&.{
        "fetch-utp",
        "data.torrent",
        try std.fmt.bufPrint(&endpoint, "{f}", .{proxy.socket.address}),
        "download",
        "7000",
    });
    try context.expect_result(downloaded, null);
    if (mode == .repeat_fin) {
        const elapsed_ms = Io.Clock.awake.now(io).toMilliseconds() - before_ms;
        try std.testing.expect(elapsed_ms >= 1000 and elapsed_ms < 3000);
    }
    try state.expect_file("download", &state.data.data);
    const result = try process.finish(io, &seeder, 3000, &state.stdout, &state.stderr);
    if (result.stderr.len != 0) std.debug.print("uTP seeder: {s}\n", .{result.stderr});
    try context.expect_result(result, null);
    _ = worker.cancel(io) catch |err| switch (err) {
        error.Canceled => {},
        else => return err,
    };
    if (mode != .repeat_fin) {
        const expected_drops: usize = if (mode == .drop_two_acks) 2 else 1;
        try std.testing.expectEqual(expected_drops, proxy.dropped);
        try std.testing.expectEqual(@as(usize, 0), proxy.replayed);
        try std.testing.expect(proxy.server_fins >= 1);
        try std.testing.expect(proxy.client_states >= expected_drops + 1);
    } else {
        try std.testing.expectEqual(@as(usize, 0), proxy.dropped);
        try std.testing.expect(proxy.replayed >= 20);
        try std.testing.expect(proxy.client_states >= 20);
    }
    try state.expect_file("data", &state.data.data);
}

test "integration utp close: lost final ACK is retransmitted before the peer disappears" {
    try run(.drop_ack);
}

test "integration utp close: repeated FINs do not extend the fixed linger deadline" {
    try run(.repeat_fin);
}

test "integration utp close: two final ACK losses recover before the fixed grace expires" {
    try run(.drop_two_acks);
}
