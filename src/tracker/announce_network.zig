const std = @import("std");
const Io = std.Io;
const proxy = @import("../net/proxy/root.zig");
const destination = @import("../net/i2p/destination.zig");
const http_url = @import("http_url.zig");
const http_client = @import("http_client.zig");
const obfuscation = @import("obfuscation.zig");
const farewell = @import("farewell.zig");
const http_gate = @import("http_gate.zig");
const reputation = @import("reputation.zig");

pub const Admission = enum { local, proxied };
pub const Use = proxy.policy.Use;

pub const Network = struct {
    proxy: ?proxy.Config = null,
    ssl_port: ?u16 = null,
    i2p_destination: []const u8 = &.{},
    obfuscated_urls: []const []const u8 = &.{},
    addresses: http_url.AddressParameters = .{},
    limits: http_client.Limits = .{},
    admitted: ?*const std.atomic.Value(bool) = null,

    pub fn announce_admitted(self: Network) bool {
        const flag = self.admitted orelse return true;
        return flag.load(.acquire);
    }

    pub fn farewells(self: Network) ?*farewell.Board {
        const gate = self.limits.gate orelse return null;
        return gate.farewells;
    }

    pub fn wait_farewell(self: Network, io: Io, key: farewell.Key) !i64 {
        const board = self.farewells() orelse return 0;
        return board.wait_answered(io, key);
    }

    pub fn enter_udp(self: Network, io: Io, url: []const u8, wait_ms: ?i64) !?http_gate.Place {
        const gate = self.limits.gate orelse return null;
        const tracker = reputation.of_text(url) orelse return null;
        return try gate.enter_udp(io, tracker, wait_ms orelse return null);
    }

    pub fn leave_udp(self: Network, io: Io, place: ?http_gate.Place) void {
        const taken = place orelse return;
        self.limits.gate.?.leave(io, taken, .unclear);
    }

    pub fn silent(self: Network, io: Io, url: []const u8) bool {
        const gate = self.limits.gate orelse return false;
        return gate.silent(io, reputation.of_text(url) orelse return false);
    }

    pub fn settle(
        self: Network,
        io: Io,
        url: []const u8,
        sent: http_gate.Sent,
        failure: ?anyerror,
    ) void {
        const gate = self.limits.gate orelse return;
        gate.settle(io, .{
            .tracker = reputation.of_text(url) orelse return,
            .start_ms = sent.start_ms,
            .outcome = if (failure) |err| sent.outcome(io, err) else .answered,
        });
    }

    pub fn validate(self: Network) !void {
        if (self.ssl_port) |port| if (port == 0) return error.InvalidPort;
        if (self.obfuscated_urls.len > obfuscation.trackers_max) return error.TooManyTrackers;
        if (self.i2p_destination.len == 0) return;
        var bytes: [destination.destination_bytes_max]u8 = undefined;
        _ = try destination.decode_base64(self.i2p_destination, &bytes);
    }

    pub fn resolution(
        self: Network,
        use: Use,
        hostname: bool,
    ) proxy.policy.Resolution {
        const active = self.proxy orelse return if (hostname) .local else .none;
        const request: proxy.policy.Request = .{ .use = use, .privacy = active.privacy };
        return proxy.policy.plan(active.policy, request, hostname).resolution;
    }

    pub fn local_lookup_allowed(self: Network, use: Use) bool {
        return self.resolution(use, true) == .local;
    }

    pub fn udp_trackers_allowed(self: Network) bool {
        return proxy.exposure(self.proxy).udp_trackers;
    }

    pub fn udp_trackers_relayed(self: Network) bool {
        const active = self.proxy orelse return false;
        return active.route(.tracker_udp) == .udp_relay;
    }

    pub fn admit(
        self: Network,
        host: []const u8,
        use: Use,
        literal: bool,
    ) !Admission {
        if (!self.announce_admitted()) return error.TrackerAnnounceLimited;
        if (!literal) try self.limits.admit_host(host);
        if (!literal and destination.is_i2p_host(host)) return error.I2pTrackerRequiresSam;
        if (use == .tracker_udp and !self.udp_trackers_allowed()) return error.SourceRouteDenied;
        return switch (self.resolution(use, !literal)) {
            .deny => error.SourceRouteDenied,
            .none, .local => .local,
            .proxy => .proxied,
        };
    }

    pub fn obfuscated(self: Network, url: http_url.Http) bool {
        for (self.obfuscated_urls) |text| {
            const parsed = http_url.parse(text) catch continue;
            if (parsed.eql(url)) return true;
        }
        return false;
    }

    pub fn obfuscated_text(self: Network, text: []const u8) bool {
        const parsed = http_url.parse(text) catch return false;
        return self.obfuscated(parsed);
    }

    pub fn announce_options(self: Network, options: http_client.Options) http_client.Options {
        var result = options;
        if (result.addresses.ipv4 == null and result.addresses.ipv6 == null) {
            result.addresses = self.addresses;
        }
        result.proxy = self.proxy;
        result.limits = self.limits;
        result.ssl_port = self.ssl_port;
        result.obfuscated = self.obfuscated(options.url);
        result.i2p_destination = if (destination.is_i2p_host(options.url.host))
            self.i2p_destination
        else
            &.{};
        return result;
    }

    pub fn scrape_options(
        self: Network,
        options: http_client.ScrapeOptions,
    ) !http_client.ScrapeOptions {
        if (self.obfuscated(options.url)) return error.ScrapeUnsupported;
        var result = options;
        result.proxy = self.proxy;
        result.limits = self.limits;
        return result;
    }
};

pub fn proxied_address(port: u16, ipv6: bool) Io.net.IpAddress {
    if (ipv6) return .{ .ip6 = .{ .bytes = @splat(0), .port = port } };
    return .{ .ip4 = .{ .bytes = @splat(0), .port = port } };
}

fn test_proxy(options: struct { dns: proxy.policy.Dns, udp_associate: bool }) proxy.Config {
    return .{
        .address = .{ .ip4 = .loopback(1080) },
        .policy = .{ .kind = .socks5, .dns = options.dns, .udp_associate = options.udp_associate },
    };
}

test "announce network: admission fails closed for UDP, I2P and proxied hostnames" {
    const direct: Network = .{};
    try std.testing.expectEqual(Admission.local, try direct.admit("t.test", .tracker_udp, false));
    try std.testing.expectError(
        error.I2pTrackerRequiresSam,
        direct.admit("tracker.i2p", .tracker_http, false),
    );
    const closed: Network = .{ .proxy = test_proxy(.{ .dns = .proxy, .udp_associate = false }) };
    try std.testing.expect(!closed.udp_trackers_allowed());
    try std.testing.expectError(
        error.SourceRouteDenied,
        closed.admit("127.0.0.1", .tracker_udp, true),
    );
    const proxied = try closed.admit("t.test", .tracker_http, false);
    try std.testing.expectEqual(Admission.proxied, proxied);
    const literal = try closed.admit("127.0.0.1", .tracker_http, true);
    try std.testing.expectEqual(Admission.local, literal);
    try std.testing.expect(!closed.local_lookup_allowed(.tracker_http));
    const relayed: Network = .{ .proxy = test_proxy(.{ .dns = .proxy, .udp_associate = true }) };
    const named = try relayed.admit("t.test", .tracker_udp, false);
    try std.testing.expectEqual(Admission.proxied, named);
    const local: Network = .{ .proxy = test_proxy(.{ .dns = .local, .udp_associate = true }) };
    try std.testing.expectEqual(Admission.local, try local.admit("t.test", .tracker_udp, false));
}

test "announce network: options select obfuscation ssl port and I2P destination per URL" {
    const network: Network = .{
        .ssl_port = 4433,
        .i2p_destination = "AAAA",
        .obfuscated_urls = &.{ "http://obfuscated.test/announce", "not a url" },
    };
    const base: http_client.Options = .{
        .address = .{ .ip4 = .loopback(80) },
        .url = try http_url.parse("http://OBFUSCATED.test:80/announce"),
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .port = 6881,
        .left_bytes = 1,
        .key = 3,
    };
    const masked = network.announce_options(base);
    try std.testing.expect(masked.obfuscated);
    try std.testing.expectEqual(@as(?u16, 4433), masked.ssl_port);
    try std.testing.expectEqual(@as(usize, 0), masked.i2p_destination.len);
    var i2p = base;
    i2p.url = try http_url.parse("http://tracker.i2p/announce");
    const garlic = network.announce_options(i2p);
    try std.testing.expect(!garlic.obfuscated);
    try std.testing.expectEqualStrings("AAAA", garlic.i2p_destination);
    try std.testing.expectError(error.ScrapeUnsupported, network.scrape_options(.{
        .address = base.address,
        .url = base.url,
        .info_hashes = &.{@as([20]u8, @splat(1))},
    }));
    try std.testing.expectError(error.InvalidPort, (Network{ .ssl_port = 0 }).validate());
    const dual: Network = .{ .addresses = .{ .ipv4 = .{ 198, 51, 100, 7 }, .ipv6 = @splat(1) } };
    const announced = dual.announce_options(base);
    try std.testing.expectEqualDeep(dual.addresses, announced.addresses);
    var explicit = base;
    explicit.addresses = .{ .ipv4 = .{ 203, 0, 113, 1 } };
    try std.testing.expectEqualDeep(explicit.addresses, dual.announce_options(explicit).addresses);
    try std.testing.expectError(
        error.I2pInvalidBase64,
        (Network{ .i2p_destination = "abc" }).validate(),
    );
}

test "announce network: active_tracker_limit admission withholds announces" {
    var flag: std.atomic.Value(bool) = .init(false);
    const network: Network = .{ .admitted = &flag };
    try std.testing.expect(!network.announce_admitted());
    try std.testing.expectError(
        error.TrackerAnnounceLimited,
        network.admit("t.test", .tracker_http, false),
    );
    flag.store(true, .release);
    try std.testing.expectEqual(Admission.local, try network.admit("t.test", .tracker_http, false));
}
