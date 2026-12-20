const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const tcp = @import("../net/tcp_deadline.zig");
const tls = @import("../tls/client.zig");
const chain = @import("../crypto/chain.zig");
pub const proxy = @import("../net/proxy/client.zig");
const policy = @import("../net/proxy/policy.zig");
const trust = @import("../crypto/trust_bundle.zig");
pub const url = @import("../tracker/http_url.zig");
pub const Route = @import("../net/proxy/policy.zig").Route;
pub const response = @import("response.zig");
const proxy_route = @import("../net/proxy/route.zig");
const ssrf = @import("../tracker/ssrf.zig");
pub const Workspace = struct {
    request: [4096]u8 = undefined,
    incoming: [4096]u8 = undefined,
    roots: trust.Cache = .{},
    tls: tls.Workspace = undefined,
};
pub const Options = struct {
    address: Io.net.IpAddress,
    route: Route = .direct,
    proxy_options: ?proxy.DialOptions = null,
    proxy_config: ?proxy_route.Config = null,
    url: url.Http,
    range: response.Range,
    deadline: Io.Clock.Timestamp,
    tls_root_der: []const u8 = &.{},
    local_network_allowed: bool = false,
};

pub fn fetch(io: Io, options: Options, workspace: *Workspace, output: []u8) !void {
    var decoder = try response.Decoder.init(options.range, output);
    errdefer @memset(output, 0);
    try fetch_stream(io, options, workspace, &decoder);
}

pub fn fetch_stream(io: Io, options: Options, workspace: *Workspace, sink: anytype) !void {
    var stream = try response.Stream.init(options.range);
    try io.checkCancel();
    try validate_configured_route(options);
    try options.url.validate();
    try validate_proxy(options);
    if (options.address.getPort() != options.url.port) return error.InvalidAddress;
    if (options.deadline.clock != .awake) return error.InvalidDeadline;
    const now = Io.Clock.awake.now(io).nanoseconds;
    if (options.deadline.raw.nanoseconds <= now) return error.Timeout;
    if (options.deadline.raw.nanoseconds - now > 60000 * std.time.ns_per_ms)
        return error.InvalidDeadline;
    const request = try encode(options, &workspace.request);
    const timeout: Io.Timeout = .{ .deadline = options.deadline };
    if (options.url.secure) {
        if (options.tls_root_der.len == 0) return error.TlsTrustRequired;
        const roots = try workspace.roots.prepare(options.tls_root_der);
        try ssrf.admit_webseed(options.address, options.local_network_allowed);
        var connection = try connect_tls(io, options, roots, &workspace.tls);
        defer connection.close();
        try connection.write(request);
        while (!stream.complete()) {
            const count = try connection.read(&workspace.incoming);
            if (count == 0) break;
            try stream.feed(workspace.incoming[0..count], sink);
        }
    } else {
        try ssrf.admit_webseed(options.address, options.local_network_allowed);
        const connection = if (options.proxy_options) |dial|
            try proxy.dial(io, dial)
        else
            try connect_plain(io, options, timeout);
        defer connection.close(io);
        try write(io, connection, timeout, request);
        while (!stream.complete()) {
            var slices = [_][]u8{&workspace.incoming};
            const result = try io.operateTimeout(.{ .net_read = .{
                .socket_handle = connection.socket.handle,
                .data = &slices,
            } }, timeout);
            const received = try result.net_read;
            if (received.data_len == 0) break;
            try stream.feed(workspace.incoming[0..received.data_len], sink);
        }
    }
    try stream.finish();
}

pub fn encode(options: Options, output: []u8) ![]const u8 {
    try options.url.validate();
    const range = options.range;
    if (range.length == 0 or range.start >= range.total or
        range.length > range.total - range.start) return error.InvalidRange;
    return std.fmt.bufPrint(output, "GET {s} HTTP/1.1\r\nHost: {s}\r\n" ++
        "Range: bytes={d}-{d}\r\nAccept-Encoding: identity\r\nConnection: close\r\n\r\n", .{
        options.url.target, options.url.authority, range.start, range.start + range.length - 1,
    }) catch error.BufferTooSmall;
}

fn write(io: Io, stream: Io.net.Stream, timeout: Io.Timeout, bytes: []const u8) !void {
    var offset: usize = 0;
    while (offset < bytes.len) {
        const result = try io.operateTimeout(.{ .net_write = .{
            .socket_handle = stream.socket.handle,
            .data = &.{bytes[offset..]},
        } }, timeout);
        const count = try result.net_write;
        if (count == 0) return error.EndOfStream;
        offset += count;
    }
}

pub fn validate_route(route: Route) !void {
    switch (route) {
        .direct => {},
        .tunnel => return error.ProxyTransportUnavailable,
        .deny => return error.SourceRouteDenied,
        .udp_relay => return error.InvalidWebseedRoute,
    }
}

fn connect_tls(
    io: Io,
    options: Options,
    roots: chain.Certificates,
    workspace: *tls.Workspace,
) !tls.Connection {
    const secure: tls.Options = .{
        .address = options.address,
        .hostname = options.url.host,
        .roots = roots,
        .timeout = .{ .deadline = options.deadline },
    };
    if (options.proxy_options) |dial| return proxy.dial_tls(io, dial, secure, workspace);
    const stream = try connect_plain(io, options, secure.timeout);
    return tls.Connection.adopt_stream(io, stream, secure, workspace);
}

fn validate_configured_route(options: Options) !void {
    const config = options.proxy_config orelse return validate_route(options.route);
    if (options.proxy_options != null) return error.SourceRouteDenied;
    if (options.route != .direct) return error.SourceRouteDenied;
    switch (config.route(.webseed_http)) {
        .direct, .tunnel => {},
        .deny, .udp_relay => return error.SourceRouteDenied,
    }
}

fn connect_plain(io: Io, options: Options, timeout: Io.Timeout) !Io.net.Stream {
    return @import("dial.zig").connect(io, .{
        .config = options.proxy_config,
        .address = options.address,
        .host = options.url.host,
        .timeout = timeout,
        .local_network_allowed = options.local_network_allowed,
    });
}

pub fn validate_proxy(options: Options) !void {
    const dial = options.proxy_options orelse {
        if (options.route == .tunnel) return error.ProxyTransportUnavailable;
        return;
    };
    if (options.route != .tunnel or dial.request.use != .webseed_http)
        return error.SourceRouteDenied;
    if (dial.request.privacy == .unknown) return error.MetadataNotAuthenticated;
    if (dial.deadline.clock != .awake or options.deadline.clock != .awake or
        dial.deadline.raw.nanoseconds != options.deadline.raw.nanoseconds)
        return error.InvalidDeadline;
    if (dial.destination.port != options.url.port) return error.InvalidProxyDestination;
    const named = dial.destination.address == .hostname;
    const decision = policy.plan(dial.config, dial.request, named);
    if (decision.route != .tunnel) return error.SourceRouteDenied;
    if (named) {
        if (!std.ascii.eqlIgnoreCase(dial.destination.address.hostname, options.url.host))
            return error.InvalidProxyDestination;
        if (decision.resolution == .local) return error.LocalResolutionRequired;
    } else {
        const numeric: Io.net.IpAddress = switch (dial.destination.address) {
            .ipv4 => |bytes| .{ .ip4 = .{ .bytes = bytes, .port = dial.destination.port } },
            .ipv6 => |bytes| .{ .ip6 = .{ .bytes = bytes, .port = dial.destination.port } },
            .hostname => return error.InvalidProxyDestination,
        };
        if (!numeric.eql(&options.address)) return error.InvalidProxyDestination;
    }
}

test "webseed client: configured proxy policy denies before sockets and rejects legacy mixing" {
    var workspace: Workspace = .{};
    var output: [3]u8 = undefined;
    var options: Options = .{
        .address = .{ .ip4 = .loopback(80) },
        .url = try url.parse("http://localhost/file"),
        .range = .{ .start = 0, .length = 3, .total = 3 },
        .deadline = .{ .clock = .awake, .raw = .fromNanoseconds(std.math.maxInt(i64)) },
        .proxy_config = .{
            .address = .{ .ip4 = .loopback(1080) },
            .policy = .{ .kind = .socks5, .webseeds = false },
        },
    };
    const io = testing_io;
    try std.testing.expectError(
        error.SourceRouteDenied,
        fetch(io, options, &workspace, &output),
    );
    options.proxy_config.?.policy.webseeds = true;
    options.route = .tunnel;
    try std.testing.expectError(error.SourceRouteDenied, validate_configured_route(options));
    options.route = .direct;
    try validate_configured_route(options);
}
