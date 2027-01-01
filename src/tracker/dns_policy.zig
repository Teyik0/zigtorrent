const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const dns = @import("../net/dns.zig");
const dns_client = @import("../net/dns_client.zig");
const preferences_module = @import("dns_preferences.zig");

const Policy = preferences_module.Policy;
const Preference = preferences_module.Preference;
const Protocol = preferences_module.Protocol;

pub const hosts_max = 16;
pub const ttl_seconds_min: u32 = 60;
pub const ttl_seconds_max: u32 = 24 * 60 * 60;
pub const ttl_seconds_absent: u32 = 60 * 60;
pub const ttl_seconds_failure: u32 = 60;

pub const Allowed = struct { rank: usize, port: u16 };

pub const Decision = union(enum) {
    denied,
    excluded,
    allowed: Allowed,

    pub fn check(self: Decision) !Allowed {
        return switch (self) {
            .denied => error.TrackerDenied,
            .excluded => error.TrackerPolicyExcluded,
            .allowed => |allowed| allowed,
        };
    }
};

pub fn decide(policy: Policy, protocol: Protocol, port: u16) Decision {
    switch (policy) {
        .unrestricted => return .{ .allowed = .{ .rank = 0, .port = port } },
        .deny_all => return .denied,
        .ordered => |listed| {
            if (policy.rank(protocol, port)) |rank| {
                return .{ .allowed = .{ .rank = rank, .port = port } };
            }
            if (protocol != .udp) return .excluded;
            for (listed, 0..) |preference, index| {
                if (preference.protocol == .udp) {
                    return .{ .allowed = .{ .rank = index, .port = preference.port } };
                }
            }
            return .excluded;
        },
    }
}

const Kind = enum { unrestricted, deny_all, ordered };

const Entry = struct {
    name: dns.Name = .{},
    expires_ms: i64 = 0,
    kind: Kind = .unrestricted,
    preferences: [preferences_module.preferences_max]Preference = undefined,
    preferences_len: u8 = 0,

    fn policy(self: *const Entry) Policy {
        return switch (self.kind) {
            .unrestricted => .unrestricted,
            .deny_all => .deny_all,
            .ordered => .{ .ordered = self.preferences[0..self.preferences_len] },
        };
    }
};

pub const Cache = struct {
    entries: [hosts_max]Entry = @splat(.{}),

    pub fn lookup(self: *const Cache, name: *const dns.Name, now_ms: i64) ?Policy {
        for (&self.entries) |*entry| {
            if (entry.name.length == 0 or !entry.name.eql(name)) continue;
            if (now_ms >= entry.expires_ms) return null;
            return entry.policy();
        }
        return null;
    }

    pub fn store(
        self: *Cache,
        name: dns.Name,
        policy: Policy,
        ttl_seconds: u32,
        now_ms: i64,
    ) !void {
        if (name.length == 0) return error.InvalidHostName;
        const listed: []const Preference = if (policy == .ordered) policy.ordered else &.{};
        if (listed.len > preferences_module.preferences_max) return error.TrackerPolicyTooLarge;
        const bounded_seconds = std.math.clamp(ttl_seconds, ttl_seconds_min, ttl_seconds_max);
        const entry = self.slot(&name, now_ms);
        entry.* = .{
            .name = name,
            .expires_ms = now_ms +| @as(i64, bounded_seconds) * std.time.ms_per_s,
            .kind = switch (policy) {
                .unrestricted => .unrestricted,
                .deny_all => .deny_all,
                .ordered => .ordered,
            },
            .preferences_len = @intCast(listed.len),
        };
        @memcpy(entry.preferences[0..listed.len], listed);
    }

    fn slot(self: *Cache, name: *const dns.Name, now_ms: i64) *Entry {
        var oldest = &self.entries[0];
        for (&self.entries) |*entry| {
            if (entry.name.length != 0 and entry.name.eql(name)) return entry;
        }
        for (&self.entries) |*entry| {
            if (entry.name.length == 0 or now_ms >= entry.expires_ms) return entry;
            if (entry.expires_ms < oldest.expires_ms) oldest = entry;
        }
        return oldest;
    }
};

pub const Options = struct { timeout_ms: u32, deadline_ms: i64 };

pub const Resolver = struct {
    cache: Cache = .{},
    server: ?Io.net.IpAddress = null,
    servers: [dns_client.resolvers_max]Io.net.IpAddress = undefined,
    servers_len: usize = 0,
    packet: [dns.packet_bytes_max]u8 = undefined,
    text: [preferences_module.text_bytes_max]u8 = undefined,
    mutex: Io.Mutex = .init,
    preferences: [preferences_module.preferences_max]Preference = undefined,

    pub fn decision(
        self: *Resolver,
        io: Io,
        host: []const u8,
        protocol: Protocol,
        port: u16,
        options: Options,
    ) !Decision {
        return decide(try self.policy(io, host, options), protocol, port);
    }

    pub fn policy(self: *Resolver, io: Io, host: []const u8, options: Options) !Policy {
        var local: [2]Io.net.IpAddress = undefined;
        if ((try dns_client.resolve_local(host, 1, null, &local)) != null) return .unrestricted;
        const name = try dns.Name.init(host);
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        const now = awake_ms(io);
        if (self.cache.lookup(&name, now)) |cached| return cached;
        const decoded = self.query(io, &name, options) catch |err| {
            if (err == error.Canceled) return err;
            const ttl_seconds = if (err == error.NameNotFound)
                ttl_seconds_absent
            else
                ttl_seconds_failure;
            try self.cache.store(name, .unrestricted, ttl_seconds, now);
            return .unrestricted;
        };
        const ttl_seconds = decoded.ttl_seconds orelse ttl_seconds_absent;
        try self.cache.store(name, decoded.policy, ttl_seconds, now);
        return self.cache.lookup(&name, now) orelse .unrestricted;
    }

    fn query(
        self: *Resolver,
        io: Io,
        name: *const dns.Name,
        options: Options,
    ) !preferences_module.Decoded {
        var last_error: anyerror = error.NoNameServers;
        for (try self.name_servers(io)) |server| {
            const response = dns_client.query_text(io, .{
                .server = server,
                .host = name.slice(),
                .timeout_ms = options.timeout_ms,
                .deadline = .{
                    .clock = .awake,
                    .raw = .fromNanoseconds(@as(i96, options.deadline_ms) * std.time.ns_per_ms),
                },
            }, &self.packet) catch |err| {
                if (err == error.Canceled) return err;
                last_error = err;
                continue;
            };
            return preferences_module.decode_detailed(response.packet, .{
                .transaction_id = response.transaction_id,
                .host = name.slice(),
            }, .{ .text = &self.text, .preferences = &self.preferences });
        }
        return last_error;
    }

    fn name_servers(self: *Resolver, io: Io) ![]const Io.net.IpAddress {
        if (self.server) |server| {
            self.servers[0] = server;
            return self.servers[0..1];
        }
        if (self.servers_len == 0) {
            self.servers_len = (try dns_client.load_resolvers(io, &self.servers)).len;
        }
        return self.servers[0..self.servers_len];
    }
};

fn awake_ms(io: Io) i64 {
    return Io.Clock.awake.now(io).toMilliseconds();
}

test "tracker DNS policy: decisions deny exclude rank and substitute UDP ports" {
    const listed = [_]Preference{
        .{ .protocol = .tcp, .port = 80 },
        .{ .protocol = .udp, .port = 6969 },
    };
    const ordered: Policy = .{ .ordered = &listed };
    try std.testing.expectEqual(Decision.denied, decide(.deny_all, .udp, 80));
    const kept = try decide(.unrestricted, .tcp, 8080).check();
    try std.testing.expectEqual(@as(u16, 8080), kept.port);
    try std.testing.expectEqual(@as(usize, 0), (try decide(ordered, .tcp, 80).check()).rank);
    const exact = try decide(ordered, .udp, 6969).check();
    try std.testing.expectEqual(@as(usize, 1), exact.rank);
    const moved = try decide(ordered, .udp, 1337).check();
    try std.testing.expectEqual(@as(u16, 6969), moved.port);
    try std.testing.expectEqual(@as(usize, 1), moved.rank);
    try std.testing.expectError(error.TrackerPolicyExcluded, decide(ordered, .tcp, 443).check());
    try std.testing.expectError(error.TrackerDenied, decide(.deny_all, .tcp, 80).check());
    const tcp_only = [_]Preference{.{ .protocol = .tcp, .port = 80 }};
    try std.testing.expectEqual(
        Decision.excluded,
        decide(.{ .ordered = &tcp_only }, .udp, 6969),
    );
}

test "tracker DNS policy: bounded cache honors clamped TTL and evicts earliest expiry" {
    var cache: Cache = .{};
    const first = try dns.Name.init("A.Example");
    const listed = [_]Preference{.{ .protocol = .udp, .port = 1 }};
    try cache.store(first, .{ .ordered = &listed }, 0, 1000);
    const cached = cache.lookup(&(try dns.Name.init("a.example.")), 1000).?;
    try std.testing.expectEqual(@as(usize, 1), cached.ordered.len);
    try std.testing.expect(@intFromPtr(cached.ordered.ptr) != @intFromPtr(&listed));
    try std.testing.expect(cache.lookup(&first, 1000 + 59_999) != null);
    try std.testing.expect(cache.lookup(&first, 1000 + 60_000) == null);
    try cache.store(first, .deny_all, std.math.maxInt(u32), 0);
    try std.testing.expect(cache.lookup(&first, 24 * 3600 * 1000 - 1).? == .deny_all);
    try std.testing.expect(cache.lookup(&first, 24 * 3600 * 1000) == null);
    var text: [16]u8 = undefined;
    for (0..hosts_max) |index| {
        const host = try std.fmt.bufPrint(&text, "h{d}.example", .{index});
        const ttl_seconds: u32 = @intCast(120 + index);
        try cache.store(try dns.Name.init(host), .unrestricted, ttl_seconds, 0);
    }
    try std.testing.expect(cache.lookup(&first, 0).? == .deny_all);
    try std.testing.expect(cache.lookup(&(try dns.Name.init("h0.example")), 0) == null);
    try std.testing.expect(cache.lookup(&(try dns.Name.init("h1.example")), 0) != null);
    try cache.store(try dns.Name.init("late.example"), .deny_all, 600, 0);
    try std.testing.expect(cache.lookup(&(try dns.Name.init("h1.example")), 0) == null);
    try std.testing.expect(cache.lookup(&(try dns.Name.init("h2.example")), 0) != null);
    try std.testing.expect(cache.lookup(&(try dns.Name.init("late.example")), 0).? == .deny_all);
    try std.testing.expectError(error.InvalidHostName, cache.store(.{}, .deny_all, 60, 0));
}

fn serve_policy(io: Io, socket: Io.net.Socket, record: []const u8) !void {
    var bytes: [512]u8 = undefined;
    const timeout: Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(2) } };
    const request = try socket.receiveTimeout(io, &bytes, timeout);
    var response: [1024]u8 = undefined;
    @memcpy(response[0..request.data.len], request.data);
    std.mem.writeInt(u16, response[2..4], 0x8180, .big);
    std.mem.writeInt(u16, response[6..8], 1, .big);
    @memcpy(response[request.data.len..][0..record.len], record);
    const packet = response[0 .. request.data.len + record.len];
    try socket.sendTimeout(io, &request.from, packet, timeout);
}

test "tracker DNS policy: resolver queries TXT once then serves the cached decision" {
    const io = testing_io;
    const server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).bind(io, .{
        .mode = .dgram,
        .protocol = .udp,
    });
    defer server.close(io);
    const record = "\xc0\x0c\x00\x10\x00\x01\x00\x00\x01\x2c\x00\x1b" ++
        "\x1aBITTORRENT UDP:6969 TCP:80";
    var future = try io.concurrent(serve_policy, .{ io, server, record });
    defer future.cancel(io) catch {};
    var resolver: Resolver = .{ .server = server.address };
    const options = Options{ .timeout_ms = 1000, .deadline_ms = awake_ms(io) + 1000 };
    const first = try resolver.decision(io, "tracker.test", .tcp, 80, options);
    try std.testing.expectEqual(@as(usize, 1), (try first.check()).rank);
    try future.await(io);
    const second = try resolver.decision(io, "TRACKER.test", .udp, 1, options);
    try std.testing.expectEqual(@as(u16, 6969), (try second.check()).port);
    const literal = try resolver.decision(io, "127.0.0.1", .tcp, 1, options);
    try std.testing.expectEqual(@as(u16, 1), (try literal.check()).port);
    const local = try resolver.decision(io, "localhost", .udp, 2, options);
    try std.testing.expectEqual(@as(u16, 2), (try local.check()).port);
}

test "tracker DNS policy: failed TXT lookups fail open with a short negative cache" {
    const io = testing_io;
    const server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).bind(io, .{
        .mode = .dgram,
        .protocol = .udp,
    });
    defer server.close(io);
    var resolver: Resolver = .{ .server = server.address };
    const options = Options{ .timeout_ms = 50, .deadline_ms = awake_ms(io) + 50 };
    const decision = try resolver.decision(io, "silent.test", .tcp, 80, options);
    try std.testing.expectEqual(@as(u16, 80), (try decision.check()).port);
    const name = try dns.Name.init("silent.test");
    const entry = resolver.cache.lookup(&name, awake_ms(io)).?;
    try std.testing.expect(entry == .unrestricted);
    try std.testing.expect(resolver.cache.lookup(&name, awake_ms(io) + 61_000) == null);
}
