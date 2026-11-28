const std = @import("std");
const Io = std.Io;
const dns = @import("../net/dns.zig");
const dns_srv = @import("../net/dns_srv.zig");

pub const Name = dns.Name;
pub const srv_prefix = "_bittorrent-tracker._tcp.";
pub const address_prefix = "bittorrent-tracker.";
pub const queries_max: u8 = 16;
pub const failures_max: u8 = 3;
pub const Method = enum { srv, address };
pub const QueryKind = enum { ptr, srv, address };
pub const Query = struct { name: Name, kind: QueryKind };
pub const Phase = enum { reverse, searching, found, exhausted, failed };
pub const Outcome = enum { found, empty, name_not_found, failure };
pub const Reverse = union(enum) { domain: Name, empty, name_not_found, failure };

pub const Config = struct {
    enabled: bool = false,
    method: Method = .srv,
};

pub fn admits(config: Config, private_torrent: bool) bool {
    return config.enabled and !private_torrent;
}

pub fn validate_external(address: Io.net.IpAddress) !void {
    const external = switch (address) {
        .ip4 => |ip4| external_ip4(ip4.bytes),
        .ip6 => |ip6| external_ip6(ip6.bytes),
    };
    if (!external) return error.LocalDiscoveryAddressNotExternal;
}

fn external_ip4(bytes: [4]u8) bool {
    const first = bytes[0];
    const second = bytes[1];
    if (first == 0 or first == 10 or first == 127 or first >= 224) return false;
    if (first == 169 and second == 254) return false;
    if (first == 172 and second & 0xf0 == 16) return false;
    if (first == 192 and second == 168) return false;
    if (first == 100 and second & 0xc0 == 64) return false;
    return true;
}

fn external_ip6(bytes: [16]u8) bool {
    const zero_prefix = std.mem.allEqual(u8, bytes[0..15], 0);
    if (zero_prefix and bytes[15] <= 1) return false;
    if (std.mem.allEqual(u8, bytes[0..10], 0) and bytes[10] == 0xff and bytes[11] == 0xff)
        return false;
    if (bytes[0] == 0xff or bytes[0] & 0xfe == 0xfc) return false;
    if (bytes[0] == 0xfe and bytes[1] & 0xc0 == 0x80) return false;
    return true;
}

pub fn reverse_query(address: Io.net.IpAddress) !Query {
    try validate_external(address);
    return .{ .name = dns_srv.reverse_name(address), .kind = .ptr };
}

pub const Candidates = struct {
    domain: Name,
    method: Method,
    offset: u8 = 0,
    done: bool = false,

    pub fn init(method: Method, domain: []const u8) !Candidates {
        return .{ .domain = try Name.init(domain), .method = method };
    }

    pub fn next(self: *Candidates) ?Query {
        while (!self.done) {
            const suffix = self.domain.slice()[self.offset..];
            if (!queryable(suffix)) {
                self.done = true;
                return null;
            }
            if (std.mem.indexOfScalar(u8, suffix, '.')) |dot| {
                self.offset += @intCast(dot + 1);
            } else self.done = true;
            if (prefixed(self.method, suffix)) |query| return query;
        }
        return null;
    }
};

fn queryable(suffix: []const u8) bool {
    if (std.mem.indexOfScalar(u8, suffix, '.') != null) return true;
    return suffix.len == 2 and std.ascii.isAlphabetic(suffix[0]) and
        std.ascii.isAlphabetic(suffix[1]);
}

fn prefixed(method: Method, suffix: []const u8) ?Query {
    const prefix = switch (method) {
        .srv => srv_prefix,
        .address => address_prefix,
    };
    if (prefix.len + suffix.len > dns.name_bytes_max) return null;
    var name: Name = .{ .length = @intCast(prefix.len + suffix.len) };
    @memcpy(name.bytes[0..prefix.len], prefix);
    @memcpy(name.bytes[prefix.len..][0..suffix.len], suffix);
    return .{ .name = name, .kind = if (method == .srv) .srv else .address };
}

pub const Discovery = struct {
    phase: Phase = .reverse,
    method: Method,
    current: Query,
    candidates: ?Candidates = null,
    queries: u8 = 0,
    failures: u8 = 0,

    pub fn init(config: Config, external: Io.net.IpAddress) !Discovery {
        if (!config.enabled) return error.LocalDiscoveryDisabled;
        return .{ .method = config.method, .current = try reverse_query(external) };
    }

    pub fn next_query(self: *const Discovery) ?Query {
        return switch (self.phase) {
            .reverse, .searching => self.current,
            .found, .exhausted, .failed => null,
        };
    }

    pub fn found_name(self: *const Discovery) ?[]const u8 {
        if (self.phase != .found) return null;
        return self.current.name.slice();
    }

    pub fn accept_reverse(self: *Discovery, result: Reverse) !void {
        if (self.phase != .reverse) return error.LocalDiscoveryPhaseInvalid;
        self.queries += 1;
        switch (result) {
            .domain => |domain| {
                self.candidates = Candidates.init(self.method, domain.slice()) catch {
                    self.phase = .exhausted;
                    return;
                };
                self.phase = .searching;
                self.advance();
            },
            .empty, .name_not_found => self.phase = .exhausted,
            .failure => self.fail(),
        }
    }

    pub fn accept(self: *Discovery, outcome: Outcome) !void {
        if (self.phase != .searching) return error.LocalDiscoveryPhaseInvalid;
        self.queries += 1;
        switch (outcome) {
            .found => self.phase = .found,
            .empty, .name_not_found => self.advance(),
            .failure => self.fail(),
        }
    }

    fn fail(self: *Discovery) void {
        self.failures += 1;
        if (self.failures == failures_max) {
            self.phase = .failed;
        } else if (self.queries >= queries_max) self.phase = .exhausted;
    }

    fn advance(self: *Discovery) void {
        std.debug.assert(self.candidates != null);
        if (self.queries >= queries_max) {
            self.phase = .exhausted;
            return;
        }
        const query = self.candidates.?.next() orelse {
            self.phase = .exhausted;
            return;
        };
        self.current = query;
    }
};

const pacbell = "adsl-69-107-0-14.dsl.pltn13.pacbell.net";
const pacbell_ip: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 69, 107, 0, 14 }, .port = 0 } };

fn expect_sequence(method: Method, domain: []const u8, expected: []const []const u8) !void {
    var candidates = try Candidates.init(method, domain);
    for (expected) |name| {
        try std.testing.expectEqualStrings(name, candidates.next().?.name.slice());
    }
    try std.testing.expect(candidates.next() == null);
    try std.testing.expect(candidates.next() == null);
}

test "local discovery: BEP22 reverse name and iterative SRV candidates" {
    const reverse = try reverse_query(pacbell_ip);
    try std.testing.expectEqual(QueryKind.ptr, reverse.kind);
    try std.testing.expectEqualStrings("14.0.107.69.in-addr.arpa", reverse.name.slice());
    try expect_sequence(.srv, pacbell, &.{
        "_bittorrent-tracker._tcp.adsl-69-107-0-14.dsl.pltn13.pacbell.net",
        "_bittorrent-tracker._tcp.dsl.pltn13.pacbell.net",
        "_bittorrent-tracker._tcp.pltn13.pacbell.net",
        "_bittorrent-tracker._tcp.pacbell.net",
    });
}

test "local discovery: BEP25 address prefix and country code TLD termination" {
    try expect_sequence(.address, pacbell, &.{
        "bittorrent-tracker.adsl-69-107-0-14.dsl.pltn13.pacbell.net",
        "bittorrent-tracker.dsl.pltn13.pacbell.net",
        "bittorrent-tracker.pltn13.pacbell.net",
        "bittorrent-tracker.pacbell.net",
    });
    try expect_sequence(.address, "Host.Example.DE.", &.{
        "bittorrent-tracker.host.example.de",
        "bittorrent-tracker.example.de",
        "bittorrent-tracker.de",
    });
    try expect_sequence(.srv, "com", &.{});
    try expect_sequence(.srv, "isp.museum", &.{"_bittorrent-tracker._tcp.isp.museum"});
    try std.testing.expectError(error.InvalidHostName, Candidates.init(.srv, "bad..name"));
}

test "local discovery: overlong candidates are skipped before the shorter suffix" {
    var long: [dns.name_bytes_max]u8 = undefined;
    var writer: Io.Writer = .fixed(&long);
    for (0..4) |_| {
        try writer.splatByteAll('a', 59);
        try writer.writeByte('.');
    }
    try writer.writeAll("example.net");
    var candidates = try Candidates.init(.srv, writer.buffered());
    var count: usize = 0;
    while (candidates.next()) |query| {
        try std.testing.expect(query.name.length <= dns.name_bytes_max);
        try std.testing.expect(std.mem.startsWith(u8, query.name.slice(), srv_prefix));
        count += 1;
    }
    try std.testing.expectEqual(@as(usize, 4), count);
}

test "local discovery: only external addresses and public torrents are admitted" {
    const rejected = [_][4]u8{
        .{ 10, 0, 0, 1 },        .{ 172, 16, 0, 1 },  .{ 172, 31, 255, 1 }, .{ 192, 168, 1, 1 },
        .{ 127, 0, 0, 1 },       .{ 169, 254, 1, 1 }, .{ 0, 0, 0, 0 },      .{ 224, 0, 0, 1 },
        .{ 255, 255, 255, 255 }, .{ 100, 64, 0, 1 },
    };
    for (rejected) |bytes| {
        try std.testing.expectError(
            error.LocalDiscoveryAddressNotExternal,
            reverse_query(.{ .ip4 = .{ .bytes = bytes, .port = 0 } }),
        );
    }
    try validate_external(.{ .ip4 = .{ .bytes = .{ 172, 32, 0, 1 }, .port = 0 } });
    var ip6: [16]u8 = @splat(0);
    for ([_]u8{ 0, 1 }) |last| {
        ip6[15] = last;
        try std.testing.expectError(
            error.LocalDiscoveryAddressNotExternal,
            validate_external(.{ .ip6 = .{ .bytes = ip6, .port = 0 } }),
        );
    }
    for ([_][2]u8{ .{ 0xfe, 0x80 }, .{ 0xfd, 0 }, .{ 0xfc, 0 }, .{ 0xff, 2 } }) |prefix| {
        ip6 = @splat(0);
        ip6[0] = prefix[0];
        ip6[1] = prefix[1];
        try std.testing.expectError(
            error.LocalDiscoveryAddressNotExternal,
            validate_external(.{ .ip6 = .{ .bytes = ip6, .port = 0 } }),
        );
    }
    ip6 = @splat(0);
    ip6[0] = 0x20;
    ip6[1] = 0x01;
    ip6[15] = 1;
    try validate_external(.{ .ip6 = .{ .bytes = ip6, .port = 0 } });
    const enabled: Config = .{ .enabled = true };
    try std.testing.expect(admits(enabled, false));
    try std.testing.expect(!admits(enabled, true));
    try std.testing.expect(!admits(.{}, false));
    try std.testing.expectError(error.LocalDiscoveryDisabled, Discovery.init(.{}, pacbell_ip));
}

test "local discovery: state machine follows the BEP22 example to pacbell.net" {
    var discovery = try Discovery.init(.{ .enabled = true }, pacbell_ip);
    try std.testing.expectEqual(QueryKind.ptr, discovery.next_query().?.kind);
    try std.testing.expectError(error.LocalDiscoveryPhaseInvalid, discovery.accept(.found));
    try discovery.accept_reverse(.{ .domain = try Name.init(pacbell) });
    for (0..3) |_| {
        try std.testing.expectEqual(QueryKind.srv, discovery.next_query().?.kind);
        try discovery.accept(.name_not_found);
    }
    const last = discovery.next_query().?;
    try std.testing.expectEqualStrings("_bittorrent-tracker._tcp.pacbell.net", last.name.slice());
    var packet: [512]u8 = undefined;
    _ = try dns_srv.encode_srv_query(1, last.name.slice(), &packet);
    try discovery.accept(.found);
    try std.testing.expectEqual(Phase.found, discovery.phase);
    try std.testing.expectEqualStrings(last.name.slice(), discovery.found_name().?);
    try std.testing.expect(discovery.next_query() == null);
    try std.testing.expectError(error.LocalDiscoveryPhaseInvalid, discovery.accept(.empty));
}

test "local discovery: exhaustion failures and missing reverse records are bounded" {
    var empty = try Discovery.init(.{ .enabled = true, .method = .address }, pacbell_ip);
    try empty.accept_reverse(.{ .domain = try Name.init(pacbell) });
    try std.testing.expectEqual(QueryKind.address, empty.next_query().?.kind);
    for (0..4) |_| try empty.accept(.empty);
    try std.testing.expectEqual(Phase.exhausted, empty.phase);
    var failing = try Discovery.init(.{ .enabled = true }, pacbell_ip);
    try failing.accept_reverse(.failure);
    try std.testing.expectEqual(Phase.reverse, failing.phase);
    try failing.accept_reverse(.{ .domain = try Name.init(pacbell) });
    try failing.accept(.failure);
    try failing.accept(.failure);
    try std.testing.expectEqual(Phase.failed, failing.phase);
    var missing = try Discovery.init(.{ .enabled = true }, pacbell_ip);
    try missing.accept_reverse(.name_not_found);
    try std.testing.expectEqual(Phase.exhausted, missing.phase);
    try std.testing.expect(missing.next_query() == null);
    var long: [dns.name_bytes_max]u8 = @splat('a');
    for (1..long.len / 2) |index| long[index * 2 - 1] = '.';
    var bounded = try Discovery.init(.{ .enabled = true }, pacbell_ip);
    try bounded.accept_reverse(.{ .domain = try Name.init(&long) });
    var steps: usize = 0;
    while (bounded.next_query() != null) : (steps += 1) try bounded.accept(.empty);
    try std.testing.expect(steps < queries_max);
}
