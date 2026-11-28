const std = @import("std");
const policy = @import("policy.zig");
const socks5 = @import("socks5.zig");
const socks4 = @import("socks4.zig");
const http = @import("http_connect.zig");
const Io = std.Io;
const tcp_deadline = @import("../tcp_deadline.zig");
const tls = @import("../../tls/client.zig");

pub const Options = struct {
    kind: policy.Kind,
    destination: socks5.Endpoint,
    credentials: ?socks5.Credentials = null,
    deadline: Io.Clock.Timestamp,
    udp: bool = false,
    dns: policy.Dns = .proxy,
};

pub const DialOptions = struct {
    proxy_address: Io.net.IpAddress,
    config: policy.Config,
    request: policy.Request,
    destination: socks5.Endpoint,
    credentials: ?socks5.Credentials = null,
    deadline: Io.Clock.Timestamp,
};

pub fn dial(io: Io, options: DialOptions) !Io.net.Stream {
    const decision = policy.plan(options.config, options.request, options.destination.address == .hostname);
    if (decision.route == .deny) return error.SourceRouteDenied;
    if (decision.route != .tunnel) return error.InvalidStreamRoute;
    if (decision.resolution == .local and options.destination.address == .hostname)
        return error.LocalResolutionRequired;
    try require_time(io, options.deadline);
    const stream = try tcp_deadline.connect(io, options.proxy_address, .{ .deadline = options.deadline });
    _ = try negotiate(io, stream, .{
        .kind = options.config.kind,
        .dns = options.config.dns,
        .destination = options.destination,
        .credentials = options.credentials,
        .deadline = options.deadline,
    });
    return stream;
}

pub fn dial_tls(io: Io, options: DialOptions, trust: tls.Options, workspace: *tls.Workspace) !tls.Connection {
    if (options.deadline.clock != .awake) return error.UnsupportedClock;
    if (trust.roots.spans.len == 0) return error.TlsTrustRequired;
    if (options.destination.address == .hostname) {
        if (!std.ascii.eqlIgnoreCase(options.destination.address.hostname, trust.hostname))
            return error.TlsHostnameMismatch;
    }
    var tls_options = trust;
    tls_options.timeout = .{ .deadline = options.deadline };
    const stream = try dial(io, options);
    return tls.Connection.adopt_stream(io, stream, tls_options, workspace);
}

pub fn negotiate(io: Io, stream: Io.net.Stream, options: Options) !?socks5.Endpoint {
    errdefer stream.close(io);
    var buffer: [8192]u8 = undefined;
    defer @memset(&buffer, 0);
    try policy.validate_dns(.{ .kind = options.kind, .dns = options.dns }, options.destination.address == .hostname);
    if (options.dns == .local and options.destination.address == .hostname)
        return error.LocalResolutionRequired;
    switch (options.kind) {
        .none => return error.ProxyRequired,
        .http_connect => {
            if (options.udp) return error.UdpUnsupported;
            var authority_buffer: [300]u8 = undefined;
            const authority = try format_authority(&authority_buffer, options.destination);
            try send(io, stream, options.deadline, try http.request(&buffer, authority, options.credentials));
            var length: usize = 0;
            while (length < buffer.len) {
                try receive(io, stream, options.deadline, buffer[length..][0..1]);
                length += 1;
                if (length >= 4 and std.mem.eql(u8, buffer[length - 4 .. length], "\r\n\r\n")) {
                    _ = try http.reply(buffer[0..length]);
                    return null;
                }
            }
            return error.HeaderTooLarge;
        },
        .socks4, .socks4a => {
            if (options.udp) return error.UdpUnsupported;
            if (options.kind == .socks4 and options.destination.address == .hostname)
                return error.ProxyDnsUnsupported;
            if (options.credentials) |credentials| {
                if (credentials.password.len != 0) return error.AuthenticationUnsupported;
            }
            const user = if (options.credentials) |value| value.username else "";
            try send(io, stream, options.deadline, try socks4.request(&buffer, options.destination, user));
            try receive(io, stream, options.deadline, buffer[0..8]);
            try socks4.reply(buffer[0..8]);
            return null;
        },
        .socks5 => return try negotiate_socks5(io, stream, options, &buffer),
    }
}

fn negotiate_socks5(io: Io, stream: Io.net.Stream, options: Options, buffer: []u8) !socks5.Endpoint {
    const method: u8 = if (options.credentials != null) 2 else 0;
    try send(io, stream, options.deadline, &.{ 5, 1, method });
    try receive(io, stream, options.deadline, buffer[0..2]);
    if (buffer[0] != 5 or buffer[1] != method) return error.AuthenticationRejected;
    if (options.credentials) |credentials| {
        try send(io, stream, options.deadline, try socks5.authenticate(buffer, credentials));
        try receive(io, stream, options.deadline, buffer[0..2]);
        if (buffer[0] != 1 or buffer[1] != 0) return error.AuthenticationRejected;
    }
    try send(io, stream, options.deadline, try socks5.request(buffer, options.destination, options.udp));
    try receive(io, stream, options.deadline, buffer[0..4]);
    if (buffer[0] != 5 or buffer[1] != 0 or buffer[2] != 0) return error.ProxyRefused;
    const length: usize = switch (buffer[3]) {
        1 => 10,
        4 => 22,
        3 => blk: {
            try receive(io, stream, options.deadline, buffer[4..5]);
            break :blk @as(usize, buffer[4]) + 7;
        },
        else => return error.InvalidAddress,
    };
    const start: usize = if (buffer[3] == 3) 5 else 4;
    try receive(io, stream, options.deadline, buffer[start..length]);
    const parsed = try socks5.reply(buffer[0..length]);
    if (parsed.endpoint.address == .hostname) return error.RelayAddressRequiresResolution;
    return parsed.endpoint;
}

fn send(io: Io, stream: Io.net.Stream, deadline: Io.Clock.Timestamp, bytes: []const u8) !void {
    var offset: usize = 0;
    while (offset < bytes.len) {
        try require_time(io, deadline);
        const result = try io.operateTimeout(.{ .net_write = .{
            .socket_handle = stream.socket.handle,
            .data = &.{bytes[offset..]},
        } }, .{ .deadline = deadline });
        const count = try result.net_write;
        if (count == 0) return error.EndOfStream;
        offset += count;
    }
}

fn receive(io: Io, stream: Io.net.Stream, deadline: Io.Clock.Timestamp, bytes: []u8) !void {
    var offset: usize = 0;
    while (offset < bytes.len) {
        try require_time(io, deadline);
        var slices = [_][]u8{bytes[offset..]};
        const result = try io.operateTimeout(.{ .net_read = .{
            .socket_handle = stream.socket.handle,
            .data = &slices,
        } }, .{ .deadline = deadline });
        const count = (try result.net_read).data_len;
        if (count == 0) return error.EndOfStream;
        offset += count;
    }
}

fn require_time(io: Io, deadline: Io.Clock.Timestamp) !void {
    if (deadline.clock.now(io).nanoseconds >= deadline.raw.nanoseconds) return error.Timeout;
    try io.checkCancel();
}

fn format_authority(buffer: []u8, endpoint: socks5.Endpoint) ![]const u8 {
    if (endpoint.port == 0) return error.InvalidPort;
    return switch (endpoint.address) {
        .hostname => |name| blk: {
            try socks5.validate_hostname(name);
            break :blk std.fmt.bufPrint(buffer, "{s}:{d}", .{ name, endpoint.port });
        },
        .ipv4 => |ip| std.fmt.bufPrint(buffer, "{d}.{d}.{d}.{d}:{d}", .{ ip[0], ip[1], ip[2], ip[3], endpoint.port }),
        .ipv6 => |ip| std.fmt.bufPrint(buffer, "[{x}:{x}:{x}:{x}:{x}:{x}:{x}:{x}]:{d}", .{
            std.mem.readInt(u16, ip[0..2], .big),
            std.mem.readInt(u16, ip[2..4], .big),
            std.mem.readInt(u16, ip[4..6], .big),
            std.mem.readInt(u16, ip[6..8], .big),
            std.mem.readInt(u16, ip[8..10], .big),
            std.mem.readInt(u16, ip[10..12], .big),
            std.mem.readInt(u16, ip[12..14], .big),
            std.mem.readInt(u16, ip[14..16], .big),
            endpoint.port,
        }),
    };
}
