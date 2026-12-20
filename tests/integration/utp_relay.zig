const std = @import("std");
const testing_io = @import("io_testing").io();
const Io = std.Io;
const network = @import("network.zig");

pub const Mode = enum { loss, noise, observe };

const Trace = struct { from_server: bool, kind: u8, id: u16, sequence: u16, ack: u16 };

pub const Relay = struct {
    socket: Io.net.Socket,
    upstream: Io.net.IpAddress,
    mode: Mode,
    client: ?Io.net.IpAddress = null,
    forwarded: usize = 0,
    dropped: usize = 0,
    duplicated: usize = 0,
    injected: usize = 0,
    traces: [128]Trace = undefined,
    trace_count: usize = 0,
    saw_fin: bool = false,

    pub fn init(upstream: Io.net.IpAddress, mode: Mode) !Relay {
        const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        return .{
            .socket = try address.bind(testing_io, .{ .mode = .dgram, .protocol = .udp }),
            .upstream = upstream,
            .mode = mode,
        };
    }

    pub fn serve(self: *Relay) !void {
        const io = testing_io;
        const timeout = network.deadline(io, if (self.mode == .observe) 30000 else 8000);
        var bytes: [2048]u8 = undefined;
        for (0..if (self.mode == .observe) @as(usize, 32768) else 512) |_| {
            const packet = try self.socket.receiveTimeout(io, &bytes, timeout);
            self.trace(packet.data, self.upstream.eql(&packet.from));
            if (self.upstream.eql(&packet.from)) {
                const client = self.client orelse return error.UnexpectedUpstream;
                if (try self.intercept(packet.data, client, timeout)) continue;
                try self.socket.sendTimeout(io, &client, packet.data, timeout);
            } else {
                if (self.client) |client| {
                    try std.testing.expect(client.eql(&packet.from));
                } else self.client = packet.from;
                try self.socket.sendTimeout(io, &self.upstream, packet.data, timeout);
            }
            self.forwarded += 1;
        }
        return error.RelayPacketLimit;
    }

    fn trace(self: *Relay, bytes: []const u8, from_server: bool) void {
        if (self.mode != .observe or bytes.len < 20 or self.trace_count == self.traces.len) return;
        const kind = bytes[0] >> 4;
        if (kind == 1) self.saw_fin = true;
        if (kind == 0 or (kind == 2 and !self.saw_fin)) return;
        self.traces[self.trace_count] = .{
            .from_server = from_server,
            .kind = kind,
            .id = std.mem.readInt(u16, bytes[2..4], .big),
            .sequence = std.mem.readInt(u16, bytes[16..18], .big),
            .ack = std.mem.readInt(u16, bytes[18..20], .big),
        };
        self.trace_count += 1;
    }

    pub fn report(self: *const Relay) void {
        std.debug.print("uTP relay={f} forwarded={d} dropped={d} traces={d}\n", .{
            self.socket.address, self.forwarded, self.dropped, self.trace_count,
        });
        for (self.traces[0..self.trace_count]) |entry| {
            std.debug.print("uTP control relay={f} server={} kind={d} cid={d} seq={d} ack={d}\n", .{
                self.socket.address, entry.from_server, entry.kind,
                entry.id,            entry.sequence,    entry.ack,
            });
        }
    }

    fn intercept(
        self: *Relay,
        packet: []const u8,
        client: Io.net.IpAddress,
        timeout: Io.Timeout,
    ) !bool {
        const io = testing_io;
        if (packet.len < 20) return error.InvalidReferencePacket;
        if (self.mode == .noise and self.injected == 0) {
            var changed: [2048]u8 = undefined;
            @memcpy(changed[0..packet.len], packet);
            changed[2] ^= 0x80;
            try self.socket.sendTimeout(io, &client, changed[0..packet.len], timeout);
            try self.socket.sendTimeout(io, &client, "\x21", timeout);
            const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
            var spoof = try address.bind(io, .{ .mode = .dgram, .protocol = .udp });
            defer spoof.close(io);
            try spoof.sendTimeout(io, &client, packet, timeout);
            self.injected = 3;
        }
        if (self.mode == .loss and packet[0] >> 4 == 0) {
            if (self.dropped == 0) {
                self.dropped = 1;
                return true;
            }
            if (self.duplicated == 0) {
                try self.socket.sendTimeout(io, &client, packet, timeout);
                self.duplicated = 1;
            }
        }
        return false;
    }
};
