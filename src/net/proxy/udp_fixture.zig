const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const socks5 = @import("socks5.zig");
const udp_associate = @import("udp_associate.zig");
const route = @import("route.zig");

pub const associations_max = 8;
pub const datagram_bytes_max = 4096;
pub const solicited_max = 16;
const accept_poll_ms = 20;
const stopped_polls_max = 500;
const relay_bytes_max = datagram_bytes_max + 3 + 4 + 255;

pub const Host = struct { name: []const u8, address: Io.net.IpAddress };
pub const Inbound = enum { any_host, solicited_only };
pub const ClientLearning = enum { declared, first_framed };
pub const Upstream = enum { none, except_callers, always };
pub const Options = struct {
    refuse_udp: bool = false,
    port: u16 = 0,
    hosts: []const Host = &.{},
    inbound: Inbound = .any_host,
    client_learning: ClientLearning = .declared,
    upstream: Upstream = .none,
};

const poll_timeout: Io.Timeout = .{ .duration = .{
    .clock = .awake,
    .raw = .fromMilliseconds(20),
} };
const io_timeout: Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(5) } };

const Slot = struct {
    control: Io.net.Stream,
    socket: Io.net.Socket,
    upstream: ?Io.net.Socket = null,
    client: ?Io.net.IpAddress,
    solicited: [solicited_max]Io.net.IpAddress = undefined,
    solicited_len: u8 = 0,
    solicited_next: u8 = 0,
    callers: [solicited_max]Io.net.IpAddress = undefined,
    callers_len: u8 = 0,
    callers_next: u8 = 0,
    closed: std.atomic.Value(bool) = .init(false),

    fn solicit(self: *Slot, destination: Io.net.IpAddress) void {
        if (self.solicits(destination)) return;
        self.solicited[self.solicited_next] = destination;
        self.solicited_next = (self.solicited_next + 1) % solicited_max;
        if (self.solicited_len < solicited_max) self.solicited_len += 1;
    }

    fn called(self: *Slot, source: Io.net.IpAddress) void {
        if (self.calls(source)) return;
        self.callers[self.callers_next] = source;
        self.callers_next = (self.callers_next + 1) % solicited_max;
        if (self.callers_len < solicited_max) self.callers_len += 1;
    }

    fn calls(self: *const Slot, source: Io.net.IpAddress) bool {
        for (self.callers[0..self.callers_len]) |address| {
            if (address.eql(&source)) return true;
        }
        return false;
    }

    fn solicits(self: *const Slot, source: Io.net.IpAddress) bool {
        for (self.solicited[0..self.solicited_len]) |address| {
            if (address.eql(&source)) return true;
        }
        return false;
    }
};

pub const Counters = struct {
    associations: std.atomic.Value(u32) = .init(0),
    refused: std.atomic.Value(u32) = .init(0),
    outbound: std.atomic.Value(u32) = .init(0),
    inbound: std.atomic.Value(u32) = .init(0),
    named: std.atomic.Value(u32) = .init(0),
    dropped: std.atomic.Value(u32) = .init(0),
    unsolicited: std.atomic.Value(u32) = .init(0),

    fn add(counter: *std.atomic.Value(u32)) void {
        _ = counter.fetchAdd(1, .acq_rel);
    }
};

pub const Server = struct {
    control: Io.net.Server,
    options: Options,
    group: Io.Group = .init,
    slots: [associations_max]Slot = undefined,
    slots_len: std.atomic.Value(u32) = .init(0),
    counters: Counters = .{},
    refusing: std.atomic.Value(bool) = .init(false),
    muted: std.atomic.Value(bool) = .init(false),
    stopping: std.atomic.Value(bool) = .init(false),

    pub fn init(io: Io, options: Options) !Server {
        const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(options.port) };
        return .{
            .control = try loopback.listen(io, .{ .reuse_address = options.port != 0 }),
            .options = options,
            .refusing = .init(options.refuse_udp),
        };
    }

    pub fn set_refusing(self: *Server, refusing: bool) void {
        self.refusing.store(refusing, .release);
    }

    pub fn mute(self: *Server) void {
        self.muted.store(true, .release);
    }

    pub fn start(self: *Server, io: Io) !void {
        try self.group.concurrent(io, accept_loop, .{ self, io });
    }

    pub fn deinit(self: *Server, io: Io) void {
        self.stopping.store(true, .release);
        self.group.cancel(io);
        for (self.slots[0..self.slots_len.load(.acquire)]) |*slot| {
            slot.socket.close(io);
            if (slot.upstream) |upstream| upstream.close(io);
            slot.control.close(io);
        }
        self.control.deinit(io);
    }

    pub fn address(self: *const Server) Io.net.IpAddress {
        return self.control.socket.address;
    }

    pub fn relay_address(self: *const Server, index: u32) ?Io.net.IpAddress {
        if (index >= self.slots_len.load(.acquire)) return null;
        return self.slots[index].socket.address;
    }

    pub fn upstream_address(self: *const Server, index: u32) ?Io.net.IpAddress {
        if (index >= self.slots_len.load(.acquire)) return null;
        const upstream = self.slots[index].upstream orelse return null;
        return upstream.address;
    }

    pub fn break_association(self: *Server, io: Io, index: u32) !void {
        if (index >= self.slots_len.load(.acquire)) return error.UnknownAssociation;
        const slot = &self.slots[index];
        if (slot.closed.swap(true, .acq_rel)) return;
        try slot.control.shutdown(io, .both);
    }

    fn accept_loop(self: *Server, io: Io) void {
        while (true) {
            self.await_client(io) catch return;
            const stream = self.control.accept(io) catch return;
            self.handle(io, stream) catch |err| {
                stream.close(io);
                if (err == error.Canceled) return;
            };
        }
    }

    fn await_client(self: *Server, io: Io) !void {
        if (builtin.os.tag == .windows) return;
        var stopped_polls: u32 = 0;
        while (true) {
            try io.checkCancel();
            if (self.stopping.load(.acquire)) stopped_polls += 1;
            if (stopped_polls > stopped_polls_max)
                @panic("UDP proxy fixture: the accept loop was never canceled");
            var descriptors = [_]std.posix.pollfd{.{
                .fd = self.control.socket.handle,
                .events = std.posix.POLL.IN,
                .revents = 0,
            }};
            if (try std.posix.poll(&descriptors, accept_poll_ms) != 0) return;
        }
    }

    fn handle(self: *Server, io: Io, stream: Io.net.Stream) !void {
        while (self.muted.load(.acquire)) try io.sleep(.fromMilliseconds(20), .awake);
        try greet(io, stream);
        var header: [4]u8 = undefined;
        try read_exact(io, stream, &header);
        if (header[0] != 5 or header[2] != 0) return error.InvalidRequest;
        const port = try read_address_port(io, stream, header[3]);
        if (header[1] != 3 or self.refusing.load(.acquire)) {
            Counters.add(&self.counters.refused);
            try write_all(io, stream, &.{ 5, 7, 0, 1, 0, 0, 0, 0, 0, 0 });
            return error.ProxyRefused;
        }
        const index = self.slots_len.load(.acquire);
        if (index >= associations_max) return error.TooManyAssociations;
        const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        const socket = try loopback.bind(io, .{ .mode = .dgram, .protocol = .udp });
        errdefer socket.close(io);
        var reply: [10]u8 = .{ 5, 0, 0, 1, 127, 0, 0, 1, 0, 0 };
        std.mem.writeInt(u16, reply[8..10], socket.address.getPort(), .big);
        const declared = self.options.client_learning == .declared and port != 0;
        const client: ?Io.net.IpAddress = if (declared) .{ .ip4 = .loopback(port) } else null;
        const upstream = if (self.options.upstream != .none)
            try loopback.bind(io, .{ .mode = .dgram, .protocol = .udp })
        else
            null;
        self.slots[index] = .{
            .control = stream,
            .socket = socket,
            .upstream = upstream,
            .client = client,
        };
        self.slots_len.store(index + 1, .release);
        Counters.add(&self.counters.associations);
        const slot = &self.slots[index];
        write_all(io, stream, &reply) catch |err| if (err == error.Canceled) io.recancel();
        self.group.concurrent(io, forward_loop, .{ self, io, slot }) catch {};
        if (upstream == null) return;
        self.group.concurrent(io, upstream_loop, .{ self, io, slot }) catch {};
    }

    fn upstream_loop(self: *Server, io: Io, slot: *Slot) void {
        var bytes: [relay_bytes_max]u8 = undefined;
        var wrapped: [relay_bytes_max]u8 = undefined;
        const upstream = slot.upstream.?;
        while (true) {
            if (slot.closed.load(.acquire)) return;
            const message = upstream.receiveTimeout(io, &bytes, poll_timeout) catch |err|
                switch (err) {
                    error.Timeout => continue,
                    else => return,
                };
            if (slot.closed.load(.acquire)) return;
            self.inbound(io, slot, message, &wrapped) catch |err| {
                if (err == error.Canceled) return;
                Counters.add(&self.counters.dropped);
            };
        }
    }

    fn forward_loop(self: *Server, io: Io, slot: *Slot) void {
        var bytes: [relay_bytes_max]u8 = undefined;
        var wrapped: [relay_bytes_max]u8 = undefined;
        while (true) {
            if (slot.closed.load(.acquire)) return;
            const message = slot.socket.receiveTimeout(io, &bytes, poll_timeout) catch |err|
                switch (err) {
                    error.Timeout => continue,
                    else => return,
                };
            if (slot.closed.load(.acquire)) return;
            if (self.muted.load(.acquire)) continue;
            if (from_client(slot, message.from, message.data, self.options.client_learning)) {
                self.outbound(io, slot, message.data) catch |err| {
                    if (err == error.Canceled) return;
                    Counters.add(&self.counters.dropped);
                };
            } else {
                slot.called(message.from);
                self.inbound(io, slot, message, &wrapped) catch |err| {
                    if (err == error.Canceled) return;
                    Counters.add(&self.counters.dropped);
                };
            }
        }
    }

    fn outbound(self: *Server, io: Io, slot: *Slot, bytes: []const u8) !void {
        if (bytes.len < 3 or bytes[0] != 0 or bytes[1] != 0 or bytes[2] != 0)
            return error.InvalidDatagram;
        const parsed = try socks5.decode_address(bytes[3..]);
        const destination = try self.resolve(parsed.endpoint);
        const payload = bytes[3 + parsed.consumed ..];
        slot.solicit(destination);
        const caller = self.options.upstream != .always and slot.calls(destination);
        const upstream = if (caller) null else slot.upstream;
        const sender = upstream orelse slot.socket;
        try sender.sendTimeout(io, &destination, payload, io_timeout);
        Counters.add(&self.counters.outbound);
        if (parsed.endpoint.address == .hostname) Counters.add(&self.counters.named);
    }

    fn inbound(
        self: *Server,
        io: Io,
        slot: *Slot,
        message: Io.net.IncomingMessage,
        wrapped: []u8,
    ) !void {
        const client = slot.client orelse return error.UnknownClient;
        if (self.options.inbound == .solicited_only and !slot.solicits(message.from)) {
            Counters.add(&self.counters.unsolicited);
            return error.UnsolicitedSource;
        }
        const bytes = try udp_associate.encode(wrapped, .{
            .destination = route.endpoint(message.from),
            .payload = message.data,
        });
        try slot.socket.sendTimeout(io, &client, bytes, io_timeout);
        Counters.add(&self.counters.inbound);
    }

    fn resolve(self: *const Server, endpoint: socks5.Endpoint) !Io.net.IpAddress {
        switch (endpoint.address) {
            .ipv4 => |bytes| return .{ .ip4 = .{ .bytes = bytes, .port = endpoint.port } },
            .ipv6 => |bytes| return .{ .ip6 = .{ .bytes = bytes, .port = endpoint.port } },
            .hostname => |name| for (self.options.hosts) |host| {
                if (!std.ascii.eqlIgnoreCase(host.name, name)) continue;
                var result = host.address;
                result.setPort(endpoint.port);
                return result;
            },
        }
        return error.UnknownHost;
    }
};

fn from_client(
    slot: *Slot,
    source: Io.net.IpAddress,
    bytes: []const u8,
    learning: ClientLearning,
) bool {
    if (slot.client) |client| return client.eql(&source);
    const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(source.getPort()) };
    if (!loopback.eql(&source)) return false;
    const framed = bytes.len >= 3 and bytes[0] == 0 and bytes[1] == 0 and bytes[2] == 0;
    if (learning == .first_framed and !framed) return false;
    slot.client = source;
    return true;
}

fn greet(io: Io, stream: Io.net.Stream) !void {
    var bytes: [257]u8 = undefined;
    try read_exact(io, stream, bytes[0..2]);
    if (bytes[0] != 5 or bytes[1] == 0) return error.InvalidGreeting;
    const methods = bytes[2..][0..bytes[1]];
    try read_exact(io, stream, methods);
    if (std.mem.indexOfScalar(u8, methods, 0) == null) return error.InvalidGreeting;
    try write_all(io, stream, &.{ 5, 0 });
}

fn read_address_port(io: Io, stream: Io.net.Stream, kind: u8) !u16 {
    var bytes: [260]u8 = undefined;
    const length: usize = switch (kind) {
        1 => 6,
        4 => 18,
        3 => blk: {
            try read_exact(io, stream, bytes[0..1]);
            break :blk @as(usize, bytes[0]) + 2;
        },
        else => return error.InvalidAddress,
    };
    try read_exact(io, stream, bytes[0..length]);
    return std.mem.readInt(u16, bytes[length - 2 ..][0..2], .big);
}

fn read_exact(io: Io, stream: Io.net.Stream, bytes: []u8) !void {
    var offset: usize = 0;
    while (offset < bytes.len) {
        var slices = [_][]u8{bytes[offset..]};
        const result = try io.operateTimeout(.{ .net_read = .{
            .socket_handle = stream.socket.handle,
            .data = &slices,
        } }, io_timeout);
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
        } }, io_timeout);
        const count = try result.net_write;
        if (count == 0) return error.EndOfStream;
        offset += count;
    }
}

fn test_inbound(inbound: Inbound) !u32 {
    const udp_relay = @import("udp_relay.zig");
    const Runtime = @import("../../io/runtime.zig").Runtime;
    const runtime = try std.testing.allocator.create(Runtime);
    defer std.testing.allocator.destroy(runtime);
    try runtime.init();
    defer runtime.deinit();
    const io = runtime.io();
    var server = try Server.init(io, .{ .inbound = inbound });
    defer server.deinit(io);
    try server.start(io);
    const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const client = try loopback.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer client.close(io);
    const stranger = try loopback.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer stranger.close(io);
    var association = try udp_relay.Association.open(io, .{
        .config = .{ .address = server.address(), .policy = .{
            .kind = .socks5,
            .udp_associate = true,
        } },
        .source = client.address,
        .deadline = io_timeout.toTimestamp(io).?,
    });
    defer association.close(io);
    const relay = association.relay;
    try stranger.sendTimeout(io, &relay.address, "unsolicited", io_timeout);
    var bytes: [128]u8 = undefined;
    var wrapped: [128]u8 = undefined;
    const short: Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(300) } };
    var delivered: u32 = 0;
    if (client.receiveTimeout(io, &bytes, short)) |message| {
        const datagram = try relay.unwrap(message.from, message.data);
        try std.testing.expect(datagram.source.eql(&stranger.address));
        try std.testing.expectEqualStrings("unsolicited", datagram.payload);
        delivered += 1;
    } else |err| if (err != error.Timeout) return err;
    const outgoing = try relay.wrap_address(&wrapped, stranger.address, "hello");
    try client.sendTimeout(io, &relay.address, outgoing, io_timeout);
    _ = try stranger.receiveTimeout(io, &bytes, io_timeout);
    try stranger.sendTimeout(io, &relay.address, "solicited", io_timeout);
    const reply = try client.receiveTimeout(io, &bytes, io_timeout);
    const solicited = try relay.unwrap(reply.from, reply.data);
    try std.testing.expectEqualStrings("solicited", solicited.payload);
    return delivered;
}

test "UDP associate fixture: any-host relays forward unsolicited peers, restricted ones do not" {
    try std.testing.expectEqual(@as(u32, 1), try test_inbound(.any_host));
    try std.testing.expectEqual(@as(u32, 0), try test_inbound(.solicited_only));
}
