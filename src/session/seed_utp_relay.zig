const std = @import("std");
const Io = std.Io;
const mux = @import("../net/utp/multiplexer.zig");
const proxy = @import("../net/proxy/root.zig");
const udp_relay = @import("../net/proxy/udp_relay.zig");
const tcp = @import("../net/tcp.zig");
const udp_send = @import("../net/udp_send.zig");

pub const association_timeout_ms_default: u32 = 10_000;
pub const keepalive_ms: u32 = 15_000;
pub const keepalive_sink_port: u16 = 9;
const control_poll_ms: u32 = 250;
pub const probe_ms_max: u32 = 1_500;
pub const probe_retry_ms: u32 = 250;
pub const probe_datagrams_max: u32 = 64;
const probe_prefix = "zt-relay-probe";
const probe_token_bytes = 16;
const probe_bytes = probe_prefix.len + probe_token_bytes;

pub fn wanted(transport: tcp.Transport, shared_listener: bool, config: ?proxy.Config) bool {
    if (transport != .utp or shared_listener) return false;
    return proxy.exposure(config).relayed_utp;
}

pub const Open = struct {
    config: proxy.Config,
    finish_us: ?u64 = null,
    peer_filter: ?mux.PeerFilter = null,
    timeout_ms: u32 = association_timeout_ms_default,
};

pub const Start = struct {
    finish_us: ?u64 = null,
    peer_filter: ?mux.PeerFilter = null,
};

pub const Listener = struct {
    association: udp_relay.Association,
    socket: Io.net.Socket,
    external: Io.net.IpAddress,
    watcher: ?Io.Future(Io.Cancelable!void) = null,
    socket_owned: bool = true,

    pub fn associate(io: Io, options: Open) !Listener {
        if (!proxy.exposure(options.config).relayed_utp) return error.ProxyExposureDenied;
        const socket = try bind_address(options.config.address).bind(io, .{
            .mode = .dgram,
            .protocol = .udp,
        });
        const association = associate_source(io, socket.address, options) catch |err| {
            socket.close(io);
            return err;
        };
        const external = learn_external(io, socket, association.relay) catch |err| {
            var opened = association;
            opened.close(io);
            socket.close(io);
            return err;
        };
        return .{ .association = association, .socket = socket, .external = external };
    }

    pub fn open(io: Io, multiplexer: *mux.Multiplexer, options: Open) !Listener {
        var listener = try associate(io, options);
        listener.start(io, multiplexer, .{
            .finish_us = options.finish_us,
            .peer_filter = options.peer_filter,
        }) catch |err| {
            listener.close(io);
            return err;
        };
        return listener;
    }

    pub fn start(self: *Listener, io: Io, multiplexer: *mux.Multiplexer, options: Start) !void {
        if (!self.socket_owned) return error.InvalidTransportState;
        try multiplexer.start_bound_options(io, self.socket, .{
            .finish_us = options.finish_us,
            .inbound_filter = .open,
            .peer_filter = options.peer_filter,
            .relay = self.association.relay,
        });
        self.socket_owned = false;
        self.watcher = io.concurrent(watch, .{ io, self.watched(), multiplexer }) catch |err|
            {
                multiplexer.stop(io) catch {};
                return err;
            };
    }

    fn watched(self: *const Listener) Watched {
        return .{
            .control = self.association.control,
            .socket = self.socket,
            .relay = self.association.relay,
        };
    }

    pub fn started(self: *const Listener) bool {
        return !self.socket_owned;
    }

    pub fn external_address(self: *const Listener) Io.net.IpAddress {
        return self.external;
    }

    pub fn close(self: *Listener, io: Io) void {
        if (self.watcher) |*watcher| watcher.cancel(io) catch {};
        if (self.socket_owned) self.socket.close(io);
        self.association.close(io);
    }
};

fn associate_source(io: Io, source: Io.net.IpAddress, options: Open) !udp_relay.Association {
    const timeout: Io.Timeout = .{ .duration = .{
        .clock = .awake,
        .raw = .fromMilliseconds(options.timeout_ms),
    } };
    return udp_relay.Association.open(io, .{
        .config = options.config,
        .source = source,
        .deadline = timeout.toTimestamp(io) orelse return error.InvalidTimeout,
    });
}

fn bind_address(proxy_address: Io.net.IpAddress) Io.net.IpAddress {
    const loopback = switch (proxy_address) {
        .ip4 => |value| value.bytes[0] == 127,
        .ip6 => |value| std.mem.eql(u8, &value.bytes, &(@as([15]u8, @splat(0)) ++ [_]u8{1})),
    };
    return switch (proxy_address) {
        .ip4 => .{ .ip4 = if (loopback) .loopback(0) else .unspecified(0) },
        .ip6 => .{ .ip6 = if (loopback) .loopback(0) else .unspecified(0) },
    };
}

pub fn learn_external(
    io: Io,
    socket: Io.net.Socket,
    relay: udp_relay.Relay,
) Io.Cancelable!Io.net.IpAddress {
    var probe: [probe_bytes]u8 = undefined;
    @memcpy(probe[0..probe_prefix.len], probe_prefix);
    io.random(probe[probe_prefix.len..]);
    var elapsed_ms: u32 = 0;
    while (elapsed_ms < probe_ms_max) : (elapsed_ms += probe_retry_ms) {
        send_probe(io, socket, relay, &probe) catch |err| switch (err) {
            error.Canceled => return error.Canceled,
            else => return relay.address,
        };
        const echoed = receive_probe(io, socket, relay, &probe) catch |err| switch (err) {
            error.Canceled => return error.Canceled,
            else => return relay.address,
        };
        if (echoed) |address| return address;
    }
    return relay.address;
}

fn send_probe(io: Io, socket: Io.net.Socket, relay: udp_relay.Relay, probe: []const u8) !void {
    var bytes: [udp_relay.header_ip_bytes_max + probe_bytes]u8 = undefined;
    const framed = try relay.wrap_address(&bytes, relay.address, probe);
    try udp_send.send(io, &socket, &relay.address, framed, retry_timeout());
}

fn receive_probe(
    io: Io,
    socket: Io.net.Socket,
    relay: udp_relay.Relay,
    probe: []const u8,
) !?Io.net.IpAddress {
    const deadline = retry_timeout().toTimestamp(io) orelse return error.InvalidTimeout;
    var bytes: [udp_relay.header_bytes_max + probe_bytes]u8 = undefined;
    for (0..probe_datagrams_max) |_| {
        const message = socket.receiveTimeout(io, &bytes, .{ .deadline = deadline }) catch |err|
            switch (err) {
                error.Timeout => return null,
                else => return err,
            };
        const datagram = relay.unwrap(message.from, message.data) catch continue;
        if (!std.mem.eql(u8, datagram.payload, probe)) continue;
        return echoed_address(datagram.source, relay.address) orelse continue;
    }
    return null;
}

pub fn echoed_address(source: Io.net.IpAddress, relay: Io.net.IpAddress) ?Io.net.IpAddress {
    if (std.meta.activeTag(source) != std.meta.activeTag(relay)) return null;
    if (source.getPort() == 0) return null;
    const unspecified = switch (source) {
        .ip4 => |value| std.mem.allEqual(u8, &value.bytes, 0),
        .ip6 => |value| std.mem.allEqual(u8, &value.bytes, 0),
    };
    if (unspecified) return null;
    return source;
}

fn retry_timeout() Io.Timeout {
    return .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(probe_retry_ms) } };
}

const Watched = struct {
    control: Io.net.Stream,
    socket: Io.net.Socket,
    relay: udp_relay.Relay,
};

fn watch(io: Io, watched: Watched, multiplexer: *mux.Multiplexer) Io.Cancelable!void {
    var elapsed_ms: u32 = keepalive_ms;
    while (!udp_relay.control_lost(io, watched.control)) {
        if (elapsed_ms >= keepalive_ms) {
            send_keepalive(io, watched.socket, watched.relay) catch |err| {
                if (err == error.Canceled) return error.Canceled;
            };
            elapsed_ms = 0;
        }
        try io.sleep(.fromMilliseconds(control_poll_ms), .awake);
        elapsed_ms +|= control_poll_ms;
    }
    multiplexer.fail(io, error.AssociationClosed);
}

pub fn keepalive_sink(relay: udp_relay.Relay) Io.net.IpAddress {
    return switch (relay.address) {
        .ip4 => .{ .ip4 = .loopback(keepalive_sink_port) },
        .ip6 => .{ .ip6 = .loopback(keepalive_sink_port) },
    };
}

fn send_keepalive(io: Io, socket: Io.net.Socket, relay: udp_relay.Relay) !void {
    var bytes: [udp_relay.header_ip_bytes_max]u8 = undefined;
    const framed = try relay.wrap_address(&bytes, keepalive_sink(relay), &.{});
    const timeout: Io.Timeout = .{ .duration = .{
        .clock = .awake,
        .raw = .fromMilliseconds(control_poll_ms),
    } };
    try socket.sendTimeout(io, &relay.address, framed, timeout);
}
