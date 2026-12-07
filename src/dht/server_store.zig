const std = @import("std");
const message = @import("message.zig");
const scrape_bloom = @import("scrape_bloom.zig");
const IpAddress = std.Io.net.IpAddress;
const Hmac = std.crypto.auth.hmac.sha2.HmacSha256;

pub const peers_max = 256;
pub const peers_per_hash_max = 16;
pub const peers_per_source_max = 8;
const ipv6_source_prefix_bytes = 8;
const ipv4_mapped_prefix = [12]u8{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff };
pub const peer_ttl_ms = 30 * std.time.ms_per_min;
pub const token_epoch_ms = 5 * std.time.ms_per_min;
pub const token_bytes = 24;
pub const Options = struct {
    source: IpAddress,
    info_hash: [20]u8,
    port: u16,
    token: []const u8,
    now_ms: u64,
    seed: bool = false,
};
pub const Lookup = struct {
    info_hash: [20]u8,
    ipv6: bool,
    now_ms: u64,
    output: []IpAddress,
    exclude_seeds: bool = false,
};
pub const TokenCheck = struct { source: IpAddress, token: []const u8, now_ms: u64 };
pub const Sample = struct { now_ms: u64, offset: usize, output: [][20]u8 };
pub const Samples = struct { hashes: []const [20]u8, total: usize };
pub const Error = error{
    InvalidDhtToken,
    InvalidDhtAddress,
    InvalidPort,
    DhtPeerStoreFull,
    DhtPeerHashFull,
    DhtClockBackwards,
    DhtTimerOverflow,
    BufferTooSmall,
    BufferOverlap,
};
const Entry = struct {
    active: bool,
    info_hash: [20]u8,
    address: IpAddress,
    expires_ms: u64,
    seed: bool = false,

    fn live(self: *const Entry, now_ms: u64) bool {
        return self.active and self.expires_ms > now_ms;
    }

    fn matches(self: *const Entry, info_hash: [20]u8, ipv6: bool) bool {
        return (self.address == .ip6) == ipv6 and
            std.mem.eql(u8, &self.info_hash, &info_hash);
    }
};

pub const Store = struct {
    secret: [32]u8,
    entries: [peers_max]Entry,
    last_now_ms: ?u64 = null,
    torrents_limit: u16 = peers_max,
    peers_per_hash_limit: u8 = peers_per_hash_max,
    peers_per_source_limit: u8 = peers_per_source_max,
    distinct_hashes: u16 = 0,

    pub fn init(secret: [32]u8) Store {
        var result: Store = .{ .secret = secret, .entries = undefined };
        for (&result.entries) |*entry| entry.active = false;
        return result;
    }

    pub fn token(self: *const Store, now_ms: u64, address: IpAddress) [token_bytes]u8 {
        return self.token_at_epoch(now_ms / token_epoch_ms, address);
    }

    pub fn announce(self: *Store, options: Options) Error!void {
        try self.check_clock(options.now_ms);
        try message.validate_address(options.source);
        if (options.port == 0) return error.InvalidPort;
        if (!self.check_token(.{
            .source = options.source,
            .token = options.token,
            .now_ms = options.now_ms,
        })) return error.InvalidDhtToken;
        const expires = std.math.add(u64, options.now_ms, peer_ttl_ms) catch
            return error.DhtTimerOverflow;
        var address = options.source;
        address.setPort(options.port);
        self.expire(options.now_ms);
        self.last_now_ms = options.now_ms;
        const counted = self.census(options.info_hash, address);
        if (counted.duplicate == null and counted.same_hash >= self.peers_per_hash_limit)
            return error.DhtPeerHashFull;
        if (counted.duplicate == null and counted.same_source >= self.peers_per_source_limit)
            return error.DhtPeerStoreFull;
        const tracked = counted.tracked;
        if (!tracked and self.distinct_hashes >= self.torrents_limit)
            return error.DhtPeerStoreFull;
        const index = counted.duplicate orelse counted.free orelse return error.DhtPeerStoreFull;
        if (!tracked) self.distinct_hashes += 1;
        self.entries[index] = .{
            .active = true,
            .info_hash = options.info_hash,
            .address = address,
            .expires_ms = expires,
            .seed = options.seed,
        };
        self.last_now_ms = options.now_ms;
    }

    const Census = struct {
        free: ?usize = null,
        duplicate: ?usize = null,
        same_hash: usize = 0,
        same_source: usize = 0,
        tracked: bool = false,
    };

    fn census(self: *const Store, info_hash: [20]u8, address: IpAddress) Census {
        var result: Census = .{};
        for (&self.entries, 0..) |*entry, index| {
            if (!entry.active) {
                if (result.free == null) result.free = index;
                continue;
            }
            if (same_source(entry.address, address)) result.same_source += 1;
            if (!std.mem.eql(u8, &entry.info_hash, &info_hash)) continue;
            result.tracked = true;
            if (!entry.matches(info_hash, address == .ip6)) continue;
            result.same_hash += 1;
            if (entry.address.eql(&address)) result.duplicate = index;
        }
        return result;
    }

    pub fn torrents_count(self: *const Store, now_ms: u64) usize {
        var count: usize = 0;
        for (&self.entries, 0..) |*entry, index| {
            if (!entry.live(now_ms)) continue;
            const first = for (self.entries[0..index]) |*previous| {
                if (previous.live(now_ms) and
                    std.mem.eql(u8, &previous.info_hash, &entry.info_hash)) break false;
            } else true;
            count += @intFromBool(first);
        }
        return count;
    }

    pub fn lookup(self: *Store, options: Lookup) Error![]const IpAddress {
        try self.check_clock(options.now_ms);
        const output = options.output[0..@min(options.output.len, peers_per_hash_max)];
        if (overlap(std.mem.asBytes(self), std.mem.sliceAsBytes(output)))
            return error.BufferOverlap;
        var count: usize = 0;
        for (&self.entries) |*entry| {
            if (entry.live(options.now_ms) and entry.matches(options.info_hash, options.ipv6) and
                !(options.exclude_seeds and entry.seed)) count += 1;
        }
        if (count > output.len) return error.BufferTooSmall;
        self.expire(options.now_ms);
        self.last_now_ms = options.now_ms;
        count = 0;
        for (&self.entries) |*entry| {
            if (!entry.live(options.now_ms) or !entry.matches(options.info_hash, options.ipv6))
                continue;
            if (options.exclude_seeds and entry.seed) continue;
            output[count] = entry.address;
            count += 1;
        }
        return output[0..count];
    }

    fn check_clock(self: *const Store, now_ms: u64) Error!void {
        if (self.last_now_ms) |last| {
            if (now_ms < last) return error.DhtClockBackwards;
        }
    }

    fn expire(self: *Store, now_ms: u64) void {
        for (&self.entries) |*entry| {
            if (!entry.active or entry.expires_ms > now_ms) continue;
            entry.active = false;
            if (!self.tracks_active(entry.info_hash)) self.distinct_hashes -= 1;
        }
    }

    fn tracks_active(self: *const Store, info_hash: [20]u8) bool {
        for (&self.entries) |*entry| {
            if (entry.active and std.mem.eql(u8, &entry.info_hash, &info_hash)) return true;
        }
        return false;
    }

    pub fn scrape(
        self: *Store,
        info_hash: [20]u8,
        now_ms: u64,
        output: *scrape_bloom.Scrape,
    ) Error!void {
        try self.check_clock(now_ms);
        self.expire(now_ms);
        self.last_now_ms = now_ms;
        output.* = .{ .seeds = .{}, .peers = .{} };
        for (&self.entries) |*entry| {
            if (!entry.live(now_ms) or !std.mem.eql(u8, &entry.info_hash, &info_hash)) continue;
            const bloom = if (entry.seed) &output.seeds else &output.peers;
            bloom.insert_address(entry.address);
        }
    }

    pub fn sample(self: *Store, options: Sample) Error!Samples {
        try self.check_clock(options.now_ms);
        if (overlap(std.mem.asBytes(self), std.mem.sliceAsBytes(options.output)))
            return error.BufferOverlap;
        self.expire(options.now_ms);
        self.last_now_ms = options.now_ms;
        var total: usize = 0;
        for (0..self.entries.len) |index| total += @intFromBool(self.first_live(index));
        if (total == 0) return .{ .hashes = options.output[0..0], .total = 0 };
        const count = @min(total, options.output.len);
        const start = options.offset % total;
        var distinct: usize = 0;
        var written: usize = 0;
        for (&self.entries, 0..) |*entry, index| {
            if (!self.first_live(index)) continue;
            const rank = (distinct + total - start) % total;
            distinct += 1;
            if (rank >= count) continue;
            options.output[rank] = entry.info_hash;
            written += 1;
        }
        std.debug.assert(written == count);
        return .{ .hashes = options.output[0..count], .total = total };
    }

    fn first_live(self: *const Store, index: usize) bool {
        const entry = &self.entries[index];
        if (!entry.active) return false;
        for (self.entries[0..index]) |*previous| {
            if (previous.active and std.mem.eql(u8, &previous.info_hash, &entry.info_hash))
                return false;
        }
        return true;
    }

    pub fn check_token(self: *const Store, options: TokenCheck) bool {
        if (options.token.len != token_bytes) return false;
        const epoch = std.mem.readInt(u64, options.token[0..8], .big);
        const current = options.now_ms / token_epoch_ms;
        if (epoch > current or current - epoch > 1) return false;
        const expected = self.token_at_epoch(epoch, options.source);
        return std.crypto.timing_safe.eql([16]u8, options.token[8..24].*, expected[8..24].*);
    }

    fn token_at_epoch(self: *const Store, epoch: u64, address: IpAddress) [token_bytes]u8 {
        var input: [25]u8 = undefined;
        std.mem.writeInt(u64, input[0..8], epoch, .big);
        const length: usize = switch (address) {
            .ip4 => |value| value: {
                input[8] = 4;
                @memcpy(input[9..13], &value.bytes);
                break :value 13;
            },
            .ip6 => |value| value: {
                input[8] = 6;
                @memcpy(input[9..25], &value.bytes);
                break :value 25;
            },
        };
        var mac: [32]u8 = undefined;
        Hmac.create(&mac, input[0..length], &self.secret);
        var result: [token_bytes]u8 = undefined;
        @memcpy(result[0..8], input[0..8]);
        @memcpy(result[8..24], mac[0..16]);
        return result;
    }
};

fn same_source(left: IpAddress, right: IpAddress) bool {
    return switch (left) {
        .ip4 => |value| right == .ip4 and std.mem.eql(u8, &value.bytes, &right.ip4.bytes),
        .ip6 => |value| right == .ip6 and same_ipv6_source(value.bytes, right.ip6.bytes),
    };
}

fn same_ipv6_source(left: [16]u8, right: [16]u8) bool {
    const mapped = std.mem.eql(u8, left[0..12], &ipv4_mapped_prefix);
    const prefix_bytes: usize = if (mapped) left.len else ipv6_source_prefix_bytes;
    return std.mem.eql(u8, left[0..prefix_bytes], right[0..prefix_bytes]);
}

fn overlap(first: []const u8, second: []const u8) bool {
    if (first.len == 0 or second.len == 0) return false;
    const left = @intFromPtr(first.ptr);
    const right = @intFromPtr(second.ptr);
    return if (left <= right) right - left < first.len else left - right < second.len;
}

fn test_address(ipv6: bool, port: u16) IpAddress {
    return if (ipv6) .{ .ip6 = .loopback(port) } else .{ .ip4 = .loopback(port) };
}

fn distinct_address(ipv6: bool, index: usize) IpAddress {
    var address: IpAddress = if (ipv6)
        .{ .ip6 = .{ .bytes = @splat(0), .port = 6881 } }
    else
        .{ .ip4 = .{ .bytes = .{ 10, 0, 0, 0 }, .port = 6881 } };
    switch (address) {
        .ip4 => |*value| std.mem.writeInt(u16, value.bytes[2..4], @intCast(index + 1), .big),
        .ip6 => |*value| {
            value.bytes[0] = 0x20;
            std.mem.writeInt(u16, value.bytes[6..8], @intCast(index + 1), .big);
        },
    }
    return address;
}

fn announce_test(store: *Store, info_hash: [20]u8, address: IpAddress, now_ms: u64) !void {
    const value = store.token(now_ms, address);
    try store.announce(.{
        .source = address,
        .info_hash = info_hash,
        .port = address.getPort(),
        .token = &value,
        .now_ms = now_ms,
    });
}

fn lookup_test(
    store: *Store,
    info_hash: [20]u8,
    ipv6: bool,
    now_ms: u64,
    output: []IpAddress,
) ![]const IpAddress {
    return store.lookup(.{
        .info_hash = info_hash,
        .ipv6 = ipv6,
        .now_ms = now_ms,
        .output = output,
    });
}

test "DHT server store: independent Node HMAC vectors bind exact IP bytes and family" {
    var secret: [32]u8 = undefined;
    for (&secret, 0..) |*byte, index| byte.* = @intCast(index);
    const store = Store.init(secret);
    const ipv4: IpAddress = .{ .ip4 = .{ .bytes = .{ 203, 0, 113, 7 }, .port = 6881 } };
    const ipv6 = try IpAddress.parseLiteral("[2001:db8::1234]:6881");
    var expected: [24]u8 = undefined;
    _ = try std.fmt.hexToBytes(&expected, "00000000000000028f1563b7706ff00ab504bd392c10d70d");
    try std.testing.expectEqualSlices(u8, &expected, &store.token(600123, ipv4));
    _ = try std.fmt.hexToBytes(&expected, "0000000000000002229ea12a146222932607481c08bba787");
    try std.testing.expectEqualSlices(u8, &expected, &store.token(600123, ipv6));
}

test "DHT server store: tokens survive port and hash changes but never another IP or family" {
    var store = Store.init(@splat(7));
    const source = test_address(false, 9000);
    const value = store.token(0, source);
    var changed = source;
    changed.setPort(10000);
    try store.announce(.{
        .source = changed,
        .info_hash = @splat(1),
        .port = 6881,
        .token = &value,
        .now_ms = 0,
    });
    try store.announce(.{
        .source = changed,
        .info_hash = @splat(2),
        .port = 6882,
        .token = &value,
        .now_ms = 0,
    });
    changed.ip4.bytes[3] = 2;
    try std.testing.expectError(error.InvalidDhtToken, store.announce(.{
        .source = changed,
        .info_hash = @splat(1),
        .port = 6881,
        .token = &value,
        .now_ms = 0,
    }));
    try std.testing.expectError(error.InvalidDhtToken, store.announce(.{
        .source = test_address(true, 9000),
        .info_hash = @splat(1),
        .port = 6881,
        .token = &value,
        .now_ms = 0,
    }));
    var output: [16]IpAddress = undefined;
    const found = try lookup_test(&store, @splat(1), false, 0, &output);
    try std.testing.expectEqual(
        @as(usize, 1),
        found.len,
    );
    try std.testing.expectEqual(
        @as(u16, 6881),
        found[0].getPort(),
    );
    try std.testing.expectEqualSlices(u8, &source.ip4.bytes, &found[0].ip4.bytes);
}

test "DHT server store: token current previous and expired epochs have exact boundaries" {
    var store = Store.init(@splat(1));
    const source = test_address(false, 6881);
    const value = store.token(0, source);
    for ([_]u64{ 0, token_epoch_ms - 1, token_epoch_ms, 2 * token_epoch_ms - 1 }) |now_ms| {
        try store.announce(.{
            .source = source,
            .info_hash = @splat(1),
            .port = 6881,
            .token = &value,
            .now_ms = now_ms,
        });
    }
    try std.testing.expectError(error.InvalidDhtToken, store.announce(.{
        .source = source,
        .info_hash = @splat(1),
        .port = 6881,
        .token = &value,
        .now_ms = 2 * token_epoch_ms,
    }));
    const future = store.token(4 * token_epoch_ms, source);
    try std.testing.expectError(error.InvalidDhtToken, store.announce(.{
        .source = source,
        .info_hash = @splat(1),
        .port = 6881,
        .token = &future,
        .now_ms = 2 * token_epoch_ms,
    }));
    var invalid = value;
    invalid[23] ^= 1;
    try std.testing.expectError(error.InvalidDhtToken, store.announce(.{
        .source = source,
        .info_hash = @splat(1),
        .port = 6881,
        .token = &invalid,
        .now_ms = 2 * token_epoch_ms - 1,
    }));
}

test "DHT server store: max_torrents bounds distinct info hashes not peers per hash" {
    var store = Store.init(@splat(7));
    store.torrents_limit = 2;
    const now_ms: u64 = 1000;
    for (0..3) |index| {
        const octet: u8 = @intCast(index + 1);
        var source: IpAddress = .{ .ip4 = .{ .bytes = .{ 10, 0, 0, octet }, .port = 1 } };
        const token_bytes_value = store.token(now_ms, source);
        const result = store.announce(.{
            .source = source,
            .info_hash = @splat(octet),
            .port = 6881,
            .token = &token_bytes_value,
            .now_ms = now_ms,
        });
        if (index < 2) try result else try std.testing.expectError(error.DhtPeerStoreFull, result);
        source.ip4.bytes[3] = 99;
        const second_token = store.token(now_ms, source);
        try store.announce(.{
            .source = source,
            .info_hash = @splat(1),
            .port = 6882,
            .token = &second_token,
            .now_ms = now_ms,
        });
    }
    try std.testing.expectEqual(@as(usize, 2), store.torrents_count(now_ms));
    try std.testing.expectEqual(@as(u16, 2), store.distinct_hashes);
}

test "DHT server store: one source cannot occupy more than its share of the store" {
    var store = Store.init(@splat(3));
    const attacker = distinct_address(false, 1);
    for (0..peers_per_source_max) |index| {
        var hash: [20]u8 = @splat(0);
        hash[0] = @intCast(index);
        try announce_test(&store, hash, attacker, 0);
    }
    try std.testing.expectError(
        error.DhtPeerStoreFull,
        announce_test(&store, @splat(0xee), attacker, 0),
    );
    var other_port = attacker;
    other_port.setPort(7000);
    try std.testing.expectError(
        error.DhtPeerStoreFull,
        announce_test(&store, @splat(0), other_port, 0),
    );
    try announce_test(&store, @splat(0), attacker, 1);
    var neighbour = distinct_address(true, 1);
    try announce_test(&store, @splat(0xee), neighbour, 1);
    for (1..peers_per_source_max) |index| {
        neighbour.ip6.bytes[15] = @intCast(index);
        var hash: [20]u8 = @splat(0x80);
        hash[0] = @intCast(index);
        try announce_test(&store, hash, neighbour, 1);
    }
    neighbour.ip6.bytes[15] = 0xff;
    try std.testing.expectError(
        error.DhtPeerStoreFull,
        announce_test(&store, @splat(0xdd), neighbour, 1),
    );
    try announce_test(&store, @splat(0xdd), distinct_address(false, 2), 1);
    try std.testing.expectEqual(store.torrents_count(1), store.distinct_hashes);
    var output: [16]IpAddress = undefined;
    _ = try lookup_test(&store, @splat(0), false, peer_ttl_ms + 1, &output);
    try std.testing.expectEqual(@as(u16, 0), store.distinct_hashes);
}

test "DHT server store: duplicate refresh extends expiry without adding an endpoint" {
    var store = Store.init(@splat(9));
    const hash: [20]u8 = @splat(1);
    const address = test_address(false, 6881);
    try announce_test(&store, hash, address, 0);
    try announce_test(&store, hash, address, peer_ttl_ms - 1);
    var output: [16]IpAddress = undefined;
    try std.testing.expectEqual(
        @as(usize, 1),
        (try lookup_test(&store, hash, false, peer_ttl_ms, &output)).len,
    );
    try std.testing.expectEqual(
        @as(usize, 1),
        (try lookup_test(&store, hash, false, 2 * peer_ttl_ms - 2, &output)).len,
    );
    try std.testing.expectEqual(
        @as(usize, 0),
        (try lookup_test(&store, hash, false, 2 * peer_ttl_ms - 1, &output)).len,
    );
}

test "DHT server store: per hash limits are separate for IPv4 and IPv6 and refresh is allowed" {
    var store = Store.init(@splat(1));
    const hash: [20]u8 = @splat(1);
    for (0..peers_per_hash_max) |index| {
        try announce_test(&store, hash, distinct_address(false, index), 0);
        try announce_test(&store, hash, distinct_address(true, index), 0);
    }
    try announce_test(&store, hash, distinct_address(false, 0), 1);
    try std.testing.expectError(
        error.DhtPeerHashFull,
        announce_test(&store, hash, distinct_address(false, 999), 1),
    );
    try std.testing.expectError(
        error.DhtPeerHashFull,
        announce_test(&store, hash, distinct_address(true, 999), 1),
    );
    var output: [16]IpAddress = undefined;
    for ([_]bool{ false, true }) |ipv6| {
        const found = try lookup_test(&store, hash, ipv6, 1, &output);
        try std.testing.expectEqual(
            @as(usize, peers_per_hash_max),
            found.len,
        );
        for (found) |address| try std.testing.expect((address == .ip6) == ipv6);
    }
}

test "DHT server store: global saturation preserves live entries and expires without eviction" {
    var store = Store.init(@splat(1));
    for (0..peers_max) |index| {
        var hash: [20]u8 = @splat(0);
        hash[0] = @intCast(index);
        try announce_test(&store, hash, distinct_address(false, index), 0);
    }
    var hash: [20]u8 = @splat(0);
    hash[1] = 1;
    try std.testing.expectError(
        error.DhtPeerStoreFull,
        announce_test(&store, hash, distinct_address(false, 999), 1),
    );
    try announce_test(&store, @splat(0), distinct_address(false, 0), 1);
    var output: [16]IpAddress = undefined;
    try std.testing.expectEqual(
        @as(usize, 1),
        (try lookup_test(&store, @splat(0), false, 1, &output)).len,
    );
    try announce_test(&store, hash, distinct_address(false, 999), peer_ttl_ms);
    try std.testing.expectEqual(
        @as(usize, 1),
        (try lookup_test(&store, hash, false, peer_ttl_ms, &output)).len,
    );
    try std.testing.expectEqual(
        @as(usize, 1),
        (try lookup_test(&store, @splat(0), false, peer_ttl_ms, &output)).len,
    );
}

test "DHT server store: clock reversal overflow and insufficient output never mutate state" {
    var store = Store.init(@splat(1));
    const address = test_address(false, 6881);
    const hash: [20]u8 = @splat(1);
    try announce_test(&store, hash, address, 100);
    const expires = store.entries[0].expires_ms;
    var output: [16]IpAddress = undefined;
    try std.testing.expectError(
        error.DhtClockBackwards,
        lookup_test(&store, hash, false, 99, &output),
    );
    try std.testing.expectError(
        error.DhtClockBackwards,
        announce_test(&store, hash, address, 99),
    );
    try std.testing.expectError(
        error.DhtTimerOverflow,
        announce_test(&store, hash, address, std.math.maxInt(u64)),
    );
    try std.testing.expectError(
        error.BufferTooSmall,
        lookup_test(&store, hash, false, 200, output[0..0]),
    );
    try std.testing.expectEqual(
        @as(?u64, 100),
        store.last_now_ms,
    );
    try std.testing.expectEqual(expires, store.entries[0].expires_ms);
    try std.testing.expect(store.entries[0].active);
    const borrowed: *[1]IpAddress = @ptrCast(&store.entries[0].address);
    try std.testing.expectError(
        error.BufferOverlap,
        lookup_test(&store, hash, false, 100, borrowed),
    );
    try std.testing.expectEqual(
        @as(?u64, 100),
        store.last_now_ms,
    );
    try std.testing.expectEqual(
        @as(usize, 0),
        (try lookup_test(&store, hash, false, peer_ttl_ms + 100, output[0..0])).len,
    );
}

test "DHT server store: invalid token lengths tags addresses and zero ports are rejected" {
    var store = Store.init(@splat(1));
    const address = test_address(false, 6881);
    const value = store.token(0, address);
    for (0..value.len) |length| {
        try std.testing.expectError(error.InvalidDhtToken, store.announce(.{
            .source = address,
            .info_hash = @splat(0),
            .port = 6881,
            .token = value[0..length],
            .now_ms = 0,
        }));
    }
    for (8..value.len) |index| {
        var changed = value;
        changed[index] ^= 1;
        try std.testing.expectError(error.InvalidDhtToken, store.announce(.{
            .source = address,
            .info_hash = @splat(0),
            .port = 6881,
            .token = &changed,
            .now_ms = 0,
        }));
    }
    var changed = address;
    changed.ip4.bytes[0] = 224;
    try std.testing.expectError(
        error.InvalidDhtAddress,
        announce_test(&store, @splat(0), changed, 0),
    );
    changed = test_address(true, 6881);
    changed.ip6.interface.index = 1;
    try std.testing.expectError(
        error.InvalidDhtAddress,
        announce_test(&store, @splat(0), changed, 0),
    );
    try std.testing.expectError(
        error.InvalidPort,
        announce_test(&store, @splat(0), test_address(false, 0), 0),
    );
    try std.testing.expectError(error.InvalidPort, store.announce(.{
        .source = address,
        .info_hash = @splat(0),
        .port = 0,
        .token = &value,
        .now_ms = 0,
    }));
    try std.testing.expectEqual(
        @as(?u64, null),
        store.last_now_ms,
    );
}

const StackCheck = struct {
    failure: ?anyerror = null,

    fn run(self: *StackCheck) void {
        self.check() catch |err| {
            self.failure = err;
        };
    }

    fn check(_: *StackCheck) !void {
        var store = Store.init(@splat(1));
        for (0..peers_max) |index| {
            var hash: [20]u8 = @splat(0);
            hash[0] = @intCast(index);
            try announce_test(&store, hash, distinct_address(index % 2 == 0, index), 0);
        }
        var output: [16]IpAddress = undefined;
        try std.testing.expectEqual(
            @as(usize, 1),
            (try lookup_test(&store, @splat(0), true, 0, &output)).len,
        );
    }
};

test "DHT server store: initialization full capacity and lookup fit a 256 KiB worker" {
    var task: StackCheck = .{};
    const worker = try std.Thread.spawn(.{ .stack_size = 256 * 1024 }, StackCheck.run, .{&task});
    worker.join();
    if (task.failure) |err| return err;
}

fn model_group(store: *Store, model: [16]u64, group: usize, now_ms: u64) !void {
    var output: [16]IpAddress = undefined;
    const found = try lookup_test(
        store,
        @splat(@intCast(group / 2)),
        group % 2 == 1,
        now_ms,
        &output,
    );
    var actual: u4 = 0;
    for (found) |address| {
        try std.testing.expect(address.getPort() >= 1000 and address.getPort() < 1004);
        const index: u2 = @intCast(address.getPort() - 1000);
        const bit = @as(u4, 1) << index;
        try std.testing.expect(actual & bit == 0);
        actual |= bit;
    }
    var expected: u4 = 0;
    for (0..4) |index| {
        if (model[group * 4 + index] > now_ms) expected |= @as(u4, 1) << @intCast(index);
    }
    try std.testing.expectEqual(expected, actual);
}

fn fuzz_store(_: void, smith: *std.testing.Smith) !void {
    var store = Store.init(smith.value([32]u8));
    var model: [16]u64 = @splat(0);
    var now_ms: u64 = 0;
    for (0..smith.index(17)) |_| {
        now_ms += smith.index(peer_ttl_ms / 2 + 1);
        const slot = smith.index(model.len);
        const group = slot / 4;
        const hash: [20]u8 = @splat(@intCast(group / 2));
        const address = test_address(group % 2 == 1, @intCast(1000 + slot % 4));
        if (smith.value(bool)) {
            try announce_test(&store, hash, address, now_ms);
            model[slot] = now_ms + peer_ttl_ms;
        } else {
            var value = store.token(now_ms, address);
            value[8 + smith.index(16)] ^= 1;
            try std.testing.expectError(error.InvalidDhtToken, store.announce(.{
                .source = address,
                .info_hash = hash,
                .port = address.getPort(),
                .token = &value,
                .now_ms = now_ms,
            }));
        }
        try model_group(&store, model, group, now_ms);
        if (now_ms != 0) {
            var output: [16]IpAddress = undefined;
            try std.testing.expectError(
                error.DhtClockBackwards,
                lookup_test(&store, hash, group % 2 == 1, now_ms - 1, &output),
            );
        }
    }
    for (0..4) |group| try model_group(&store, model, group, now_ms);
}

test "DHT server store: bounded model fuzz checks announcements expiry dedup and hostile tokens" {
    try std.testing.fuzz({}, fuzz_store, .{});
}

fn announce_seed(store: *Store, info_hash: [20]u8, address: IpAddress, seed: bool) !void {
    const value = store.token(0, address);
    try store.announce(.{
        .source = address,
        .info_hash = info_hash,
        .port = address.getPort(),
        .token = &value,
        .now_ms = 0,
        .seed = seed,
    });
}

test "BEP33 server store: seed flags feed scrape filters and noseed lookups" {
    var store = Store.init(@splat(5));
    const seed: IpAddress = .{ .ip4 = .{ .bytes = .{ 203, 0, 113, 1 }, .port = 7001 } };
    const leech: IpAddress = .{ .ip4 = .{ .bytes = .{ 203, 0, 113, 2 }, .port = 7002 } };
    const leech6 = try IpAddress.parseLiteral("[2001:db8::2]:7003");
    try announce_seed(&store, @splat(1), seed, true);
    try announce_seed(&store, @splat(1), leech, false);
    try announce_seed(&store, @splat(1), leech6, false);
    try announce_seed(&store, @splat(2), seed, false);
    var output: [16]IpAddress = undefined;
    const peers = try store.lookup(.{
        .info_hash = @splat(1),
        .ipv6 = false,
        .now_ms = 0,
        .output = &output,
        .exclude_seeds = true,
    });
    try std.testing.expectEqual(@as(usize, 1), peers.len);
    try std.testing.expect(peers[0].eql(&leech));
    var scrape: scrape_bloom.Scrape = undefined;
    try store.scrape(@splat(1), 0, &scrape);
    try std.testing.expect(scrape.seeds.contains_ip_bytes(&seed.ip4.bytes));
    try std.testing.expect(scrape.peers.contains_ip_bytes(&leech.ip4.bytes));
    try std.testing.expect(scrape.peers.contains_ip_bytes(&leech6.ip6.bytes));
    try std.testing.expectApproxEqAbs(@as(f64, 1), scrape.seeds.estimate(), 0.6);
    try std.testing.expectApproxEqAbs(@as(f64, 2), scrape.peers.estimate(), 0.6);
    try store.scrape(@splat(1), peer_ttl_ms, &scrape);
    try std.testing.expectApproxEqAbs(@as(f64, 0), scrape.peers.estimate(), 0.6);
    try std.testing.expectError(error.DhtClockBackwards, store.scrape(@splat(1), 0, &scrape));
}

test "BEP51 server store: samples are distinct rotating and bounded" {
    var store = Store.init(@splat(6));
    for (1..6) |hash| {
        for (0..2) |port| {
            const address = test_address(port == 1, @intCast(8000 + hash));
            try announce_seed(&store, @splat(@intCast(hash)), address, false);
        }
    }
    var output: [3][20]u8 = undefined;
    var seen: [6]bool = @splat(false);
    for (0..2) |round| {
        const samples = try store.sample(.{ .now_ms = 0, .offset = round * 3, .output = &output });
        try std.testing.expectEqual(@as(usize, 5), samples.total);
        try std.testing.expectEqual(@as(usize, 3), samples.hashes.len);
        for (samples.hashes) |hash| seen[hash[0]] = true;
    }
    for (seen[1..]) |value| try std.testing.expect(value);
    var wide: [16][20]u8 = undefined;
    const all = try store.sample(.{ .now_ms = 0, .offset = 0, .output = &wide });
    try std.testing.expectEqual(@as(usize, 5), all.hashes.len);
    for (all.hashes, 0..) |hash, index| {
        for (all.hashes[0..index]) |previous| try std.testing.expect(previous[0] != hash[0]);
    }
    const expired = try store.sample(.{ .now_ms = peer_ttl_ms, .offset = 0, .output = &wide });
    try std.testing.expectEqual(@as(usize, 0), expired.total);
    try std.testing.expectEqual(@as(usize, 0), expired.hashes.len);
}

test "DHT server store: configured dht_max_peers caps stored peers per hash" {
    var store = Store.init(@splat(1));
    store.peers_per_hash_limit = 3;
    const hash: [20]u8 = @splat(1);
    for (0..3) |index| {
        try announce_test(&store, hash, test_address(false, @intCast(1000 + index)), 0);
    }
    try std.testing.expectError(
        error.DhtPeerHashFull,
        announce_test(&store, hash, test_address(false, 9999), 1),
    );
    try announce_test(&store, hash, test_address(false, 1000), 1);
}
