const std = @import("std");

pub const Kind = enum { none, http_connect, socks4, socks4a, socks5 };
pub const Dns = enum { local, proxy };
pub const Use = enum {
    peer_tcp,
    tracker_http,
    webseed_http,
    peer_utp,
    tracker_udp,
    dht,
    lsd,
    nat_mapping,
    publication,
    bootstrap_dns,
};
pub const Route = enum { direct, tunnel, udp_relay, deny };
pub const Privacy = enum { public, private, unknown };
pub const Config = struct {
    kind: Kind = .none,
    dns: Dns = .proxy,
    require_proxy: bool = true,
    peers: bool = true,
    trackers: bool = true,
    webseeds: bool = true,
    discovery: bool = false,
    udp_associate: bool = false,
};
pub const Request = struct { use: Use, privacy: Privacy = .unknown };

pub fn decide(config: Config, request: Request) Route {
    const discovery = switch (request.use) {
        .dht, .lsd, .bootstrap_dns => true,
        else => false,
    };
    if (discovery and request.privacy != .public) return .deny;
    if (config.kind == .none) return if (config.require_proxy) .deny else .direct;
    if (request.use == .lsd or request.use == .nat_mapping or
        request.use == .publication) return .deny;
    const enabled = switch (request.use) {
        .peer_tcp, .peer_utp => config.peers,
        .tracker_http, .tracker_udp => config.trackers,
        .webseed_http => config.webseeds,
        .dht, .bootstrap_dns => config.discovery,
        else => false,
    };
    if (!enabled) return if (config.require_proxy) .deny else .direct;
    if (request.use == .bootstrap_dns) return .deny;
    const udp = switch (request.use) {
        .peer_utp, .tracker_udp, .dht => true,
        else => false,
    };
    if (udp) return if (config.kind == .socks5 and config.udp_associate)
        .udp_relay
    else
        .deny;
    return .tunnel;
}

pub fn validate_dns(config: Config, hostname: bool) !void {
    if (hostname and config.dns == .proxy and config.kind == .socks4)
        return error.ProxyDnsUnsupported;
}

pub const Resolution = enum { none, local, proxy, deny };
pub const Decision = struct { route: Route, resolution: Resolution };

pub fn plan(config: Config, request: Request, hostname: bool) Decision {
    const route = decide(config, request);
    if (route == .deny) return .{ .route = .deny, .resolution = .deny };
    if (!hostname) return .{ .route = route, .resolution = .none };
    if (route == .direct) return .{ .route = route, .resolution = .local };
    if (config.dns == .local) return .{ .route = route, .resolution = .local };
    if (config.kind == .socks4) return .{ .route = .deny, .resolution = .deny };
    return .{ .route = route, .resolution = .proxy };
}

test "DNS plan requires explicit local permission and never resolves denied routes" {
    const request: Request = .{ .use = .peer_tcp, .privacy = .public };
    const remote = plan(.{ .kind = .socks5 }, request, true);
    try std.testing.expectEqual(Resolution.proxy, remote.resolution);
    const local = plan(.{ .kind = .socks5, .dns = .local }, request, true);
    try std.testing.expectEqual(Resolution.local, local.resolution);
    const unsupported = plan(.{ .kind = .socks4 }, request, true);
    try std.testing.expectEqual(Route.deny, unsupported.route);
    const bootstrap = plan(.{ .kind = .socks5, .discovery = true }, .{ .use = .bootstrap_dns, .privacy = .public }, true);
    try std.testing.expectEqual(Resolution.deny, bootstrap.resolution);
}

test "restricted proxy policy never returns direct" {
    inline for (std.meta.tags(Kind)) |kind| {
        inline for (std.meta.tags(Use)) |use| {
            try std.testing.expect(decide(.{ .kind = kind }, .{ .use = use }) != .direct);
        }
    }
    try std.testing.expectEqual(Route.deny, decide(.{ .kind = .socks5, .udp_associate = true, .discovery = true }, .{ .use = .dht }));
    try std.testing.expectError(error.ProxyDnsUnsupported, validate_dns(.{ .kind = .socks4 }, true));
}
