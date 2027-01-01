const std = @import("std");
const Io = std.Io;

const ids_max = 8;
const syn_type = 4;
const wait_ms_max = 10_000;

pub const Peer = struct {
    socket: ?Io.net.Socket = null,
    address: Io.net.IpAddress = .{ .ip4 = .loopback(0) },
    ids: [ids_max]u16 = undefined,
    ids_len: usize = 0,

    pub fn open(self: *Peer, io: Io) !void {
        const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        const socket = try loopback.bind(io, .{ .mode = .dgram, .protocol = .udp });
        self.* = .{ .socket = socket, .address = socket.address };
    }

    pub fn close(self: *Peer, io: Io) void {
        if (self.socket) |*socket| socket.close(io);
        self.socket = null;
    }

    pub fn expect_silence(self: *Peer, io: Io, duration_ms: u32) !void {
        const socket = self.socket orelse return error.SocketNotListening;
        var bytes: [2048]u8 = undefined;
        _ = socket.receiveTimeout(io, &bytes, .{ .duration = .{
            .clock = .awake,
            .raw = .fromMilliseconds(duration_ms),
        } }) catch |err| {
            if (err == error.Timeout) return;
            return err;
        };
        return error.TestUnexpectedPacket;
    }

    pub fn repeat_gap_ms(self: *Peer, io: Io) !i64 {
        const socket = self.socket orelse return error.SocketNotListening;
        var bytes: [2048]u8 = undefined;
        var first: ?struct { id: u16, time_ms: i64 } = null;
        while (true) {
            const message = try socket.receiveTimeout(io, &bytes, .{ .duration = .{
                .clock = .awake,
                .raw = .fromMilliseconds(wait_ms_max),
            } });
            if (message.data.len < 4 or message.data[0] >> 4 != syn_type) continue;
            const id = std.mem.readInt(u16, message.data[2..4], .big);
            const time_ms = Io.Clock.awake.now(io).toMilliseconds();
            if (first) |sent| if (sent.id == id) return time_ms - sent.time_ms;
            first = .{ .id = id, .time_ms = time_ms };
        }
    }

    pub fn ignore(self: *Peer, io: Io, connections: usize) !void {
        const socket = self.socket orelse return error.SocketNotListening;
        const target = self.ids_len + connections;
        while (self.ids_len < target) {
            var bytes: [2048]u8 = undefined;
            const message = try socket.receiveTimeout(io, &bytes, .{ .duration = .{
                .clock = .awake,
                .raw = .fromMilliseconds(wait_ms_max),
            } });
            if (message.data.len < 4 or message.data[0] >> 4 != syn_type) continue;
            const id = std.mem.readInt(u16, message.data[2..4], .big);
            if (std.mem.indexOfScalar(u16, self.ids[0..self.ids_len], id) != null) continue;
            self.ids[self.ids_len] = id;
            self.ids_len += 1;
        }
    }
};
