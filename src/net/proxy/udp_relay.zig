const std = @import("std");
const testing_io = @import("../../io/testing.zig").io();
const Io = std.Io;
const socks5 = @import("socks5.zig");
const udp_associate = @import("udp_associate.zig");
const route = @import("route.zig");
const client = @import("client.zig");
const tcp_deadline = @import("../tcp_deadline.zig");

pub const header_ip_bytes_max = 3 + 19;
pub const header_bytes_max = 3 + 4 + socks5_hostname_bytes_max;
pub const socks5_hostname_bytes_max = 255;

pub const Datagram = struct { source: Io.net.IpAddress, payload: []const u8 };
pub const NamedDatagram = struct { source: socks5.Endpoint, payload: []const u8 };

pub const Relay = struct {
    address: Io.net.IpAddress,

    pub fn wrap(
        self: Relay,
        output: []u8,
        destination: socks5.Endpoint,
        payload: []const u8,
    ) ![]const u8 {
        try udp_associate.validate_relay(route.endpoint(self.address));
        return udp_associate.encode(output, .{ .destination = destination, .payload = payload });
    }

    pub fn wrap_address(
        self: Relay,
        output: []u8,
        destination: Io.net.IpAddress,
        payload: []const u8,
    ) ![]const u8 {
        return self.wrap(output, route.endpoint(destination), payload);
    }

    pub fn unwrap_named(
        self: Relay,
        from: Io.net.IpAddress,
        bytes: []const u8,
    ) !NamedDatagram {
        if (!from.eql(&self.address)) return error.UnexpectedRelay;
        const relay_endpoint = route.endpoint(self.address);
        const association: udp_associate.Association = .{ .relay = relay_endpoint };
        const packet = try association.receive(relay_endpoint, bytes);
        return .{ .source = packet.destination, .payload = packet.payload };
    }

    pub fn unwrap(self: Relay, from: Io.net.IpAddress, bytes: []const u8) !Datagram {
        const named = try self.unwrap_named(from, bytes);
        return .{ .source = try ip_address(named.source), .payload = named.payload };
    }
};

pub const Route = struct {
    mutex: Io.Mutex = .init,
    relay: ?Relay = null,
    revision: u64 = 0,

    pub fn reopened_since(self: *Route, io: Io, revision: *u64) bool {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.revision == revision.*) return false;
        revision.* = self.revision;
        return self.relay != null;
    }

    pub fn load(self: *Route, io: Io) ?Relay {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return self.relay;
    }

    pub fn store(self: *Route, io: Io, relay: ?Relay) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.relay = relay;
        self.revision +%= 1;
    }
};

pub fn ip_address(endpoint: socks5.Endpoint) !Io.net.IpAddress {
    return switch (endpoint.address) {
        .ipv4 => |bytes| .{ .ip4 = .{ .bytes = bytes, .port = endpoint.port } },
        .ipv6 => |bytes| .{ .ip6 = .{ .bytes = bytes, .port = endpoint.port } },
        .hostname => error.RelayHostnameSource,
    };
}

pub const Destination = struct {
    address: Io.net.IpAddress,
    host_bytes: [socks5_hostname_bytes_max]u8 = undefined,
    host_len: u8 = 0,

    pub fn init(address: Io.net.IpAddress, host: []const u8) !Destination {
        if (address.getPort() == 0) return error.InvalidPort;
        var result: Destination = .{ .address = address };
        if (host.len == 0) return result;
        try socks5.validate_hostname(host);
        @memcpy(result.host_bytes[0..host.len], host);
        result.host_len = @intCast(host.len);
        return result;
    }

    pub fn named(self: *const Destination) bool {
        return self.host_len != 0;
    }

    pub fn endpoint(self: *const Destination) socks5.Endpoint {
        if (!self.named()) return route.endpoint(self.address);
        return .{
            .address = .{ .hostname = self.host_bytes[0..self.host_len] },
            .port = self.address.getPort(),
        };
    }

    pub fn matches(self: *const Destination, source: socks5.Endpoint) bool {
        if (self.named()) return source.port == self.address.getPort();
        return udp_associate.equal(route.endpoint(self.address), source);
    }
};

pub const OpenOptions = struct {
    config: route.Config,
    source: ?Io.net.IpAddress = null,
    deadline: Io.Clock.Timestamp,
};

pub const Association = struct {
    control: Io.net.Stream,
    relay: Relay,

    pub fn open(io: Io, options: OpenOptions) !Association {
        const config = options.config;
        if (config.policy.kind != .socks5 or !config.policy.udp_associate)
            return error.SourceRouteDenied;
        const control = try tcp_deadline.connect(io, config.address, .{
            .deadline = options.deadline,
        });
        const reply = try client.negotiate(io, control, .{
            .kind = .socks5,
            .dns = config.policy.dns,
            .destination = associate_source(options.source, config.address),
            .credentials = config.credentials,
            .deadline = options.deadline,
            .udp = true,
        });
        errdefer control.close(io);
        const relay = relay_address(reply orelse return error.InvalidReply, config.address);
        try udp_associate.validate_relay(route.endpoint(relay));
        if (options.source) |source| {
            if (std.meta.activeTag(source) != std.meta.activeTag(relay))
                return error.AddressFamilyUnsupported;
        }
        return .{ .control = control, .relay = .{ .address = relay } };
    }

    pub fn close(self: *Association, io: Io) void {
        self.control.close(io);
        self.* = undefined;
    }
};

const control_poll: Io.Timeout = .{ .duration = .{
    .clock = .awake,
    .raw = .fromMilliseconds(250),
} };

pub fn watch_control(io: Io, control: Io.net.Stream) Io.Cancelable!void {
    var byte: [1]u8 = undefined;
    while (true) {
        var slices = [_][]u8{&byte};
        const result = io.operateTimeout(.{ .net_read = .{
            .socket_handle = control.socket.handle,
            .data = &slices,
        } }, control_poll) catch |err| switch (err) {
            error.Timeout => continue,
            error.Canceled => return error.Canceled,
            else => return,
        };
        const count = (result.net_read catch return).data_len;
        if (count == 0) return;
    }
}

pub fn control_lost(io: Io, control: Io.net.Stream) bool {
    var byte: [1]u8 = undefined;
    var slices = [_][]u8{&byte};
    const instant: Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(1) } };
    const result = io.operateTimeout(.{ .net_read = .{
        .socket_handle = control.socket.handle,
        .data = &slices,
    } }, instant) catch |err| switch (err) {
        error.Timeout => return false,
        error.Canceled => {
            io.recancel();
            return false;
        },
        else => return true,
    };
    const count = (result.net_read catch return true).data_len;
    return count == 0;
}

pub fn associate_source(
    source: ?Io.net.IpAddress,
    proxy_address: Io.net.IpAddress,
) socks5.Endpoint {
    const local = source orelse return switch (proxy_address) {
        .ip4 => .{ .address = .{ .ipv4 = @splat(0) }, .port = 0 },
        .ip6 => .{ .address = .{ .ipv6 = @splat(0) }, .port = 0 },
    };
    return switch (local) {
        .ip4 => .{ .address = .{ .ipv4 = @splat(0) }, .port = local.getPort() },
        .ip6 => .{ .address = .{ .ipv6 = @splat(0) }, .port = local.getPort() },
    };
}

pub fn relay_address(
    reply: socks5.Endpoint,
    proxy_address: Io.net.IpAddress,
) Io.net.IpAddress {
    var result: Io.net.IpAddress = switch (reply.address) {
        .ipv4 => |bytes| .{ .ip4 = .{ .bytes = bytes, .port = reply.port } },
        .ipv6 => |bytes| .{ .ip6 = .{ .bytes = bytes, .port = reply.port } },
        .hostname => proxy_address,
    };
    const unspecified = switch (result) {
        .ip4 => |value| std.mem.allEqual(u8, &value.bytes, 0),
        .ip6 => |value| std.mem.allEqual(u8, &value.bytes, 0),
    };
    if (unspecified) {
        result = proxy_address;
        result.setPort(reply.port);
    }
    return result;
}

test "UDP relay: wrap and unwrap pin the relay and preserve the peer source" {
    const relay: Relay = .{ .address = .{ .ip4 = .loopback(9000) } };
    const peer: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 10, 0, 0, 7 }, .port = 6881 } };
    var buffer: [64]u8 = undefined;
    const wrapped = try relay.wrap_address(&buffer, peer, "utp");
    try std.testing.expectEqual(@as(usize, 10 + 3), wrapped.len);
    const datagram = try relay.unwrap(relay.address, wrapped);
    try std.testing.expect(datagram.source.eql(&peer));
    try std.testing.expectEqualStrings("utp", datagram.payload);
    const stranger: Io.net.IpAddress = .{ .ip4 = .loopback(9001) };
    try std.testing.expectError(error.UnexpectedRelay, relay.unwrap(stranger, wrapped));
    for (0..wrapped.len - 3) |length| {
        if (relay.unwrap(relay.address, wrapped[0..length])) |_| {
            return error.TestUnexpectedResult;
        } else |_| {}
    }
    var fragment = buffer;
    fragment[2] = 1;
    const fragmented = fragment[0..wrapped.len];
    try std.testing.expectError(error.FragmentUnsupported, relay.unwrap(relay.address, fragmented));
}

test "UDP relay: hostname destinations stay remote and match by port" {
    const placeholder: Io.net.IpAddress = .{ .ip4 = .{ .bytes = @splat(0), .port = 6969 } };
    const destination = try Destination.init(placeholder, "tracker.test");
    try std.testing.expectEqualStrings("tracker.test", destination.endpoint().address.hostname);
    const resolved: socks5.Endpoint = .{ .address = .{ .ipv4 = .{ 192, 0, 2, 1 } }, .port = 6969 };
    try std.testing.expect(destination.matches(resolved));
    var wrong = resolved;
    wrong.port = 6970;
    try std.testing.expect(!destination.matches(wrong));
    try std.testing.expectError(error.InvalidHostname, Destination.init(placeholder, "a b"));
    const relay: Relay = .{ .address = .{ .ip4 = .loopback(9000) } };
    var buffer: [64]u8 = undefined;
    const wrapped = try relay.wrap(&buffer, destination.endpoint(), "x");
    try std.testing.expectError(error.RelayHostnameSource, relay.unwrap(relay.address, wrapped));
    const named = try relay.unwrap_named(relay.address, wrapped);
    try std.testing.expectEqualStrings("tracker.test", named.source.address.hostname);
}

test "UDP relay: wildcard relay replies fall back to the proxy host" {
    const proxy_address: Io.net.IpAddress = .{ .ip4 = .{
        .bytes = .{ 192, 0, 2, 9 },
        .port = 1080,
    } };
    const reply: socks5.Endpoint = .{ .address = .{ .ipv4 = @splat(0) }, .port = 4000 };
    const relay = relay_address(reply, proxy_address);
    try std.testing.expectEqual(@as(u16, 4000), relay.getPort());
    try std.testing.expectEqualSlices(u8, &.{ 192, 0, 2, 9 }, &relay.ip4.bytes);
    const unknown = associate_source(null, proxy_address);
    try std.testing.expectEqual(@as(u16, 0), unknown.port);
    const bound = associate_source(.{ .ip4 = .loopback(5000) }, proxy_address);
    try std.testing.expectEqual(@as(u16, 5000), bound.port);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0 }, &bound.address.ipv4);
}

const EarlyCancel = struct {
    requested: std.atomic.Value(bool) = .init(false),
    observed: std.atomic.Value(bool) = .init(false),
};

fn probe_after_early_cancel(
    io: Io,
    control: Io.net.Stream,
    signal: *EarlyCancel,
) Io.Cancelable!void {
    const previous = io.swapCancelProtection(.blocked);
    while (!signal.requested.load(.acquire)) {
        io.sleep(.fromMilliseconds(1), .awake) catch unreachable;
    }
    io.sleep(.fromMilliseconds(50), .awake) catch unreachable;
    _ = io.swapCancelProtection(previous);
    const lost = control_lost(io, control);
    signal.observed.store(!lost, .release);
    try io.sleep(.fromSeconds(30), .awake);
}

test "UDP relay: a cancel seen while polling the control stream reaches the next cancel point" {
    const io = testing_io;
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var server = try local.listen(io, .{ .reuse_address = true });
    defer server.deinit(io);
    var control = try server.socket.address.connect(io, .{ .mode = .stream, .protocol = .tcp });
    defer control.close(io);
    var accepted = try server.accept(io);
    defer accepted.close(io);
    var signal: EarlyCancel = .{};
    var future = try io.concurrent(probe_after_early_cancel, .{ io, control, &signal });
    const started_ms = Io.Clock.awake.now(io).toMilliseconds();
    signal.requested.store(true, .release);
    try std.testing.expectError(error.Canceled, future.cancel(io));
    const elapsed_ms = Io.Clock.awake.now(io).toMilliseconds() - started_ms;
    try std.testing.expect(signal.observed.load(.acquire));
    try std.testing.expect(elapsed_ms < 5000);
}
