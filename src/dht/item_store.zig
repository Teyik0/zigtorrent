const std = @import("std");
const in_place = @import("../io/in_place.zig");
const mutable_item = @import("mutable_item.zig");

pub const items_max = 64;
pub const item_ttl_ms = 2 * std.time.ms_per_hour;
pub const value_bytes_max = mutable_item.value_bytes_max;
pub const salt_bytes_max = mutable_item.salt_bytes_max;
pub const Error = error{
    DhtItemValueTooLarge,
    DhtItemSaltTooLarge,
    DhtItemSequenceInvalid,
    DhtItemSignatureInvalid,
    DhtItemSequenceStale,
    DhtItemCasMismatch,
    DhtItemStoreFull,
    DhtClockBackwards,
    DhtTimerOverflow,
    WriteFailed,
};

pub const Item = struct {
    active: bool = false,
    mutable: bool = false,
    target: [20]u8 = @splat(0),
    expires_ms: u64 = 0,
    key: [mutable_item.key_bytes]u8 = @splat(0),
    signature: [mutable_item.signature_bytes]u8 = @splat(0),
    seq: i64 = 0,
    salt_len: u8 = 0,
    salt: [salt_bytes_max]u8 = @splat(0),
    value_len: u16 = 0,
    value: [value_bytes_max]u8 = @splat(0),

    pub fn value_bytes(self: *const Item) []const u8 {
        return self.value[0..self.value_len];
    }

    pub fn salt_bytes(self: *const Item) []const u8 {
        return self.salt[0..self.salt_len];
    }

    fn live(self: *const Item, now_ms: u64) bool {
        return self.active and self.expires_ms > now_ms;
    }
};

pub const Immutable = struct { value: []const u8, now_ms: u64 };
pub const Mutable = struct {
    key: [mutable_item.key_bytes]u8,
    signature: [mutable_item.signature_bytes]u8,
    seq: i64,
    salt: []const u8,
    value: []const u8,
    cas: ?i64 = null,
    now_ms: u64,
};

pub const Store = struct {
    items: [items_max]Item = undefined,
    items_used: u8 = 0,
    last_now_ms: ?u64 = null,
    items_limit: u16 = items_max,
    lifetime_ms: u64 = item_ttl_ms,

    pub fn reset(self: *Store) void {
        self.items_used = 0;
        self.last_now_ms = null;
    }

    pub fn get(self: *Store, target: [20]u8, now_ms: u64) Error!?*const Item {
        try self.advance(now_ms);
        const index = self.find(target, now_ms) orelse return null;
        return &self.items[index];
    }

    pub fn put_immutable(self: *Store, options: Immutable) Error![20]u8 {
        if (options.value.len > value_bytes_max) return error.DhtItemValueTooLarge;
        try self.check_clock(options.now_ms);
        const expires_ms = try expiry(options.now_ms, self.lifetime_ms);
        const target = mutable_item.immutable_target(options.value);
        const index = self.find(target, options.now_ms) orelse
            self.free(options.now_ms) orelse return error.DhtItemStoreFull;
        try self.advance(options.now_ms);
        const item = &self.items[index];
        item.* = .{ .active = true, .target = target, .expires_ms = expires_ms };
        item.value_len = @intCast(options.value.len);
        @memcpy(item.value[0..options.value.len], options.value);
        return target;
    }

    pub fn put_mutable(self: *Store, options: Mutable) Error![20]u8 {
        try mutable_item.verify(.{
            .key = options.key,
            .signature = options.signature,
            .signed = .{ .salt = options.salt, .seq = options.seq, .value = options.value },
        });
        try self.check_clock(options.now_ms);
        const expires_ms = try expiry(options.now_ms, self.lifetime_ms);
        const target = mutable_item.mutable_target(options.key, options.salt);
        const existing = self.find(target, options.now_ms);
        if (existing) |index| try check_update(&self.items[index], options);
        const index = existing orelse self.free(options.now_ms) orelse
            return error.DhtItemStoreFull;
        try self.advance(options.now_ms);
        const item = &self.items[index];
        item.* = .{
            .active = true,
            .mutable = true,
            .target = target,
            .expires_ms = expires_ms,
            .key = options.key,
            .signature = options.signature,
            .seq = options.seq,
            .salt_len = @intCast(options.salt.len),
            .value_len = @intCast(options.value.len),
        };
        @memcpy(item.salt[0..options.salt.len], options.salt);
        @memcpy(item.value[0..options.value.len], options.value);
        return target;
    }

    fn used_items(self: *const Store) []const Item {
        return self.items[0..self.items_used];
    }

    pub fn live_count(self: *const Store, now_ms: u64) usize {
        var count: usize = 0;
        for (self.used_items()) |*item| count += @intFromBool(item.live(now_ms));
        return count;
    }

    fn find(self: *const Store, target: [20]u8, now_ms: u64) ?usize {
        for (self.used_items(), 0..) |*item, index| {
            if (item.live(now_ms) and std.mem.eql(u8, &item.target, &target)) return index;
        }
        return null;
    }

    fn free(self: *Store, now_ms: u64) ?usize {
        if (self.live_count(now_ms) >= self.items_limit) return null;
        for (self.used_items(), 0..) |*item, index| {
            if (!item.live(now_ms)) return index;
        }
        if (self.items_used == items_max) return null;
        self.items[self.items_used].active = false;
        self.items_used += 1;
        return self.items_used - 1;
    }

    fn check_clock(self: *const Store, now_ms: u64) Error!void {
        if (self.last_now_ms) |last| {
            if (now_ms < last) return error.DhtClockBackwards;
        }
    }

    fn advance(self: *Store, now_ms: u64) Error!void {
        try self.check_clock(now_ms);
        for (self.items[0..self.items_used]) |*item| {
            if (item.active and item.expires_ms <= now_ms) item.active = false;
        }
        self.last_now_ms = now_ms;
    }
};

fn expiry(now_ms: u64, lifetime_ms: u64) Error!u64 {
    if (lifetime_ms == std.math.maxInt(u64)) return lifetime_ms;
    return std.math.add(u64, now_ms, lifetime_ms) catch error.DhtTimerOverflow;
}

fn check_update(item: *const Item, options: Mutable) Error!void {
    if (options.cas) |cas| {
        if (cas != item.seq) return error.DhtItemCasMismatch;
    }
    if (options.seq < item.seq) return error.DhtItemSequenceStale;
    if (options.seq == item.seq and !std.mem.eql(u8, item.value_bytes(), options.value))
        return error.DhtItemSequenceStale;
}

const Ed25519 = std.crypto.sign.Ed25519;

fn signed_put(key_pair: Ed25519.KeyPair, seq: i64, value: []const u8, now_ms: u64) !Mutable {
    return .{
        .key = key_pair.public_key.toBytes(),
        .signature = try mutable_item.sign(key_pair, .{ .salt = "", .seq = seq, .value = value }),
        .seq = seq,
        .salt = "",
        .value = value,
        .now_ms = now_ms,
    };
}

test "BEP44 item store: immutable put is content addressed and expires after two hours" {
    var store: Store = undefined;
    in_place.assign_defaults(Store, &store);
    const target = try store.put_immutable(.{ .value = "12:Hello World!", .now_ms = 1000 });
    const item = (try store.get(target, 1000)).?;
    try std.testing.expect(!item.mutable);
    try std.testing.expectEqualStrings("12:Hello World!", item.value_bytes());
    try std.testing.expect(try store.get(target, 1000 + item_ttl_ms) == null);
    try std.testing.expectEqual(@as(usize, 0), store.live_count(1000 + item_ttl_ms));
    try std.testing.expectError(error.DhtClockBackwards, store.get(target, 999));
    const large: [value_bytes_max + 1]u8 = @splat('x');
    try std.testing.expectError(
        error.DhtItemValueTooLarge,
        store.put_immutable(.{ .value = &large, .now_ms = 1000 + item_ttl_ms }),
    );
}

test "BEP44 item store: mutable seq monotonicity cas and signature checks" {
    var store: Store = undefined;
    in_place.assign_defaults(Store, &store);
    const key_pair = try Ed25519.KeyPair.generateDeterministic(@splat(3));
    const first = try signed_put(key_pair, 5, "1:a", 0);
    const target = try store.put_mutable(first);
    try std.testing.expectEqual(@as(i64, 5), (try store.get(target, 0)).?.seq);
    _ = try store.put_mutable(first);
    try std.testing.expectError(
        error.DhtItemSequenceStale,
        store.put_mutable(try signed_put(key_pair, 4, "1:b", 0)),
    );
    try std.testing.expectError(
        error.DhtItemSequenceStale,
        store.put_mutable(try signed_put(key_pair, 5, "1:b", 0)),
    );
    var cas = try signed_put(key_pair, 6, "1:c", 0);
    cas.cas = 4;
    try std.testing.expectError(error.DhtItemCasMismatch, store.put_mutable(cas));
    cas.cas = 5;
    _ = try store.put_mutable(cas);
    const item = (try store.get(target, 0)).?;
    try std.testing.expectEqual(@as(i64, 6), item.seq);
    try std.testing.expectEqualStrings("1:c", item.value_bytes());
    var forged = try signed_put(key_pair, 7, "1:d", 0);
    forged.value = "1:e";
    try std.testing.expectError(error.DhtItemSignatureInvalid, store.put_mutable(forged));
    try std.testing.expectEqualStrings("1:c", (try store.get(target, 0)).?.value_bytes());
}

test "BEP44 item store: configured max_dht_items refuses before fixed capacity" {
    var store: Store = .{ .items_limit = 2 };
    _ = try store.put_immutable(.{ .value = "1:a", .now_ms = 0 });
    _ = try store.put_immutable(.{ .value = "1:b", .now_ms = 0 });
    _ = try store.put_immutable(.{ .value = "1:a", .now_ms = 1 });
    try std.testing.expectError(
        error.DhtItemStoreFull,
        store.put_immutable(.{ .value = "1:c", .now_ms = 1 }),
    );
    try std.testing.expectEqual(@as(usize, 2), store.live_count(1));
    _ = try store.put_immutable(.{ .value = "1:c", .now_ms = item_ttl_ms + 1 });
}

test "BEP44 item store: capacity is fixed and refuses without eviction" {
    var store: Store = undefined;
    in_place.assign_defaults(Store, &store);
    var value: [8]u8 = undefined;
    for (0..items_max) |index| {
        const text = try std.fmt.bufPrint(&value, "i{d}e", .{index});
        _ = try store.put_immutable(.{ .value = text, .now_ms = 0 });
    }
    try std.testing.expectError(
        error.DhtItemStoreFull,
        store.put_immutable(.{ .value = "4:full", .now_ms = 0 }),
    );
    _ = try store.put_immutable(.{ .value = "i0e", .now_ms = 0 });
    _ = try store.put_immutable(.{ .value = "4:full", .now_ms = item_ttl_ms });
    try std.testing.expectEqual(@as(usize, 1), store.live_count(item_ttl_ms));
}

test "BEP44 item store: reset forgets items and slots grow only on demand" {
    var store: Store = undefined;
    in_place.assign_defaults(Store, &store);
    _ = try store.put_immutable(.{ .value = "1:a", .now_ms = 0 });
    _ = try store.put_immutable(.{ .value = "1:b", .now_ms = 0 });
    try std.testing.expectEqual(@as(u8, 2), store.items_used);
    store.reset();
    try std.testing.expectEqual(@as(u8, 0), store.items_used);
    try std.testing.expectEqual(@as(usize, 0), store.live_count(0));
    const target = try store.put_immutable(.{ .value = "1:c", .now_ms = 0 });
    try std.testing.expectEqual(@as(u8, 1), store.items_used);
    try std.testing.expect((try store.get(target, 0)) != null);
}

test "BEP44 item store: configured lifetime expires items and zero never expires" {
    var short: Store = .{ .lifetime_ms = 5000 };
    _ = try short.put_immutable(.{ .value = "1:a", .now_ms = 1000 });
    try std.testing.expectEqual(@as(usize, 1), short.live_count(5999));
    try std.testing.expectEqual(@as(usize, 0), short.live_count(6000));
    var forever: Store = .{ .lifetime_ms = std.math.maxInt(u64) };
    _ = try forever.put_immutable(.{ .value = "1:a", .now_ms = 1000 });
    try std.testing.expectEqual(@as(usize, 1), forever.live_count(1000 + 100 * item_ttl_ms));
}
