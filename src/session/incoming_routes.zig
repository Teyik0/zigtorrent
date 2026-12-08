const std = @import("std");

pub const routes_max = 16;
pub const routes_capacity_max = 8192;
pub const identities_max = 2;
pub const Ticket = struct { index: u16, generation: u64, handle: u32 };
pub const Registration = struct {
    handle: u32,
    hashes: []const [20]u8,
    ready: bool = true,
};
pub const Entry = struct {
    handle: u32 = 0,
    generation: u64 = 0,
    ready: bool = false,
    hashes: [identities_max][20]u8 = undefined,
    obfuscated: [identities_max][20]u8 = undefined,
    hashes_len: u8 = 0,
};

pub const Registry = struct {
    entries_inline: [routes_max]Entry = @splat(.{}),
    entries_attached: []Entry = &.{},
    generation: u64 = 0,

    pub fn attach(self: *Registry, storage: []Entry) void {
        std.debug.assert(storage.len <= routes_capacity_max);
        for (storage) |*entry| entry.* = .{};
        self.entries_attached = storage;
    }

    pub fn table(self: *Registry) []Entry {
        if (self.entries_attached.len != 0) return self.entries_attached;
        return &self.entries_inline;
    }

    pub fn view(self: *const Registry) []const Entry {
        if (self.entries_attached.len != 0) return self.entries_attached;
        return &self.entries_inline;
    }

    pub fn register(self: *Registry, registration: Registration) !Ticket {
        try self.validate(registration);
        var free: ?usize = null;
        var found: ?usize = null;
        for (self.view(), 0..) |entry, index| {
            if (entry.handle == registration.handle) found = index;
            if (entry.handle == 0 and free == null) free = index;
        }
        const index = found orelse free orelse return error.TooManyIncomingRoutes;
        const previous = &self.table()[index];
        if (previous.handle == registration.handle and previous.ready == registration.ready and
            previous.hashes_len == registration.hashes.len and std.mem.eql(
            u8,
            std.mem.sliceAsBytes(previous.hashes[0..previous.hashes_len]),
            std.mem.sliceAsBytes(registration.hashes),
        )) return self.ticket(index);
        if (self.generation == std.math.maxInt(u64)) return error.GenerationExhausted;
        var replacement: Entry = .{
            .handle = registration.handle,
            .generation = self.generation + 1,
            .ready = registration.ready,
            .hashes_len = @intCast(registration.hashes.len),
        };
        @memcpy(replacement.hashes[0..registration.hashes.len], registration.hashes);
        for (registration.hashes, 0..) |identity, slot|
            replacement.obfuscated[slot] = obfuscated_hash(identity);
        self.generation = replacement.generation;
        self.table()[index] = replacement;
        return self.ticket(index);
    }

    pub fn set_ready(self: *Registry, handle: u32, ready: bool) !Ticket {
        if (handle == 0) return error.InvalidHandle;
        for (self.table(), 0..) |*entry, index| {
            if (entry.handle != handle) continue;
            if (entry.ready != ready) {
                if (self.generation == std.math.maxInt(u64)) return error.GenerationExhausted;
                self.generation += 1;
                entry.ready = ready;
                entry.generation = self.generation;
            }
            return self.ticket(index);
        }
        return error.InvalidHandle;
    }

    pub fn remove(self: *Registry, handle: u32) bool {
        if (handle == 0) return false;
        for (self.table()) |*entry| {
            if (entry.handle != handle) continue;
            entry.* = .{};
            return true;
        }
        return false;
    }

    pub fn clear(self: *Registry) void {
        for (self.table()) |*entry| entry.* = .{};
    }

    pub fn lookup(self: *const Registry, hash: [20]u8) ?Ticket {
        for (self.view(), 0..) |entry, index| {
            if (entry.handle == 0 or !entry.ready) continue;
            for (entry.hashes[0..entry.hashes_len]) |identity|
                if (std.mem.eql(u8, &identity, &hash)) return self.ticket(index);
        }
        return null;
    }

    pub fn lookup_obfuscated(self: *const Registry, route: [20]u8) ?[20]u8 {
        for (self.view()) |entry| {
            if (entry.handle == 0 or !entry.ready) continue;
            const identities = entry.hashes[0..entry.hashes_len];
            for (identities, entry.obfuscated[0..entry.hashes_len]) |identity, expected| {
                if (std.crypto.timing_safe.eql([20]u8, expected, route)) return identity;
            }
        }
        return null;
    }

    pub fn current(self: *const Registry, lease: Ticket) bool {
        const entries = self.view();
        if (lease.index >= entries.len or lease.handle == 0) return false;
        const entry = &entries[lease.index];
        return entry.ready and entry.handle == lease.handle and
            entry.generation == lease.generation;
    }

    fn ticket(self: *const Registry, index: usize) Ticket {
        const entry = &self.view()[index];
        return .{
            .index = @intCast(index),
            .generation = entry.generation,
            .handle = entry.handle,
        };
    }

    fn validate(self: *const Registry, registration: Registration) !void {
        if (registration.handle == 0) return error.InvalidHandle;
        if (registration.hashes.len == 0 or registration.hashes.len > identities_max)
            return error.InvalidIncomingRoute;
        for (registration.hashes, 0..) |hash, index| {
            for (registration.hashes[0..index]) |previous|
                if (std.mem.eql(u8, &previous, &hash)) return error.DuplicateIncomingHash;
            for (self.view()) |entry| {
                if (entry.handle == 0 or entry.handle == registration.handle) continue;
                for (entry.hashes[0..entry.hashes_len]) |previous|
                    if (std.mem.eql(u8, &previous, &hash)) return error.DuplicateIncomingHash;
            }
        }
    }
};

pub fn obfuscated_hash(identity: [20]u8) [20]u8 {
    var state = std.crypto.hash.Sha1.init(.{});
    state.update("req2");
    state.update(&identity);
    return state.finalResult();
}

test "incoming routes: MSE SKEY lookup covers v1 and truncated v2 identities of ready owners" {
    var registry: Registry = .{};
    const v1: [20]u8 = @splat(1);
    const v2_truncated: [20]u8 = @splat(2);
    const other: [20]u8 = @splat(3);
    _ = try registry.register(.{ .handle = 1, .hashes = &.{ v1, v2_truncated } });
    _ = try registry.register(.{ .handle = 2, .hashes = &.{other}, .ready = false });
    try std.testing.expectEqualSlices(u8, &v1, &registry.lookup_obfuscated(obfuscated_hash(v1)).?);
    try std.testing.expectEqualSlices(
        u8,
        &v2_truncated,
        &registry.lookup_obfuscated(obfuscated_hash(v2_truncated)).?,
    );
    try std.testing.expect(registry.lookup_obfuscated(obfuscated_hash(other)) == null);
    try std.testing.expect(registry.lookup_obfuscated(v1) == null);
    _ = try registry.set_ready(2, true);
    try std.testing.expect(registry.lookup_obfuscated(obfuscated_hash(other)) != null);
}

test "incoming routes: hybrid identities select one owner and caller storage is copied" {
    var registry: Registry = .{};
    var hashes: [2][20]u8 = .{ @splat(1), @splat(2) };
    const ticket = try registry.register(.{ .handle = 7, .hashes = &hashes });
    @memset(std.mem.asBytes(&hashes), 0xff);
    try std.testing.expectEqualDeep(ticket, registry.lookup(@splat(1)).?);
    try std.testing.expectEqualDeep(ticket, registry.lookup(@splat(2)).?);
    try std.testing.expect(registry.lookup(@splat(3)) == null);
    try std.testing.expect(registry.current(ticket));
}

test "incoming routes: pause resume removal and same-handle reuse invalidate old tickets" {
    var registry: Registry = .{};
    const old = try registry.register(.{ .handle = 1, .hashes = &.{@splat(1)} });
    _ = try registry.set_ready(1, false);
    try std.testing.expect(!registry.current(old));
    try std.testing.expect(registry.lookup(@splat(1)) == null);
    const resumed = try registry.set_ready(1, true);
    try std.testing.expect(!registry.current(old) and registry.current(resumed));
    try std.testing.expect(registry.remove(1));
    const reused = try registry.register(.{ .handle = 1, .hashes = &.{@splat(2)} });
    try std.testing.expectEqual(old.index, reused.index);
    try std.testing.expect(!registry.current(old) and !registry.current(resumed));
    try std.testing.expect(registry.current(reused));
    registry.clear();
    const reopened = try registry.register(.{ .handle = 1, .hashes = &.{@splat(2)} });
    try std.testing.expect(!registry.current(reused) and registry.current(reopened));
}

test "incoming routes: hostile counts conflicts and duplicates fail transactionally" {
    var registry: Registry = .{};
    const old = try registry.register(.{ .handle = 1, .hashes = &.{@splat(1)}, .ready = false });
    const generation = registry.generation;
    try std.testing.expectError(error.InvalidHandle, registry.register(.{
        .handle = 0,
        .hashes = &.{},
    }));
    try std.testing.expectError(error.InvalidIncomingRoute, registry.register(.{
        .handle = 2,
        .hashes = &.{},
    }));
    try std.testing.expectError(error.InvalidIncomingRoute, registry.register(.{
        .handle = 2,
        .hashes = &.{ @splat(2), @splat(3), @splat(4) },
    }));
    try std.testing.expectError(error.DuplicateIncomingHash, registry.register(.{
        .handle = 2,
        .hashes = &.{@splat(1)},
    }));
    try std.testing.expectError(error.DuplicateIncomingHash, registry.register(.{
        .handle = 1,
        .hashes = &.{ @splat(2), @splat(2) },
    }));
    try std.testing.expectEqual(generation, registry.generation);
    const ready = try registry.set_ready(1, true);
    try std.testing.expectEqual(old.index, ready.index);
    try std.testing.expect(registry.current(ready));
}

test "incoming routes: full registry accepts updates and slot release preserves other owners" {
    var registry: Registry = .{};
    for (0..routes_max) |index| _ = try registry.register(.{
        .handle = @intCast(index + 1),
        .hashes = &.{@splat(@intCast(index + 1))},
    });
    const previous = registry.lookup(@splat(1)).?;
    try std.testing.expectError(error.TooManyIncomingRoutes, registry.register(.{
        .handle = 99,
        .hashes = &.{@splat(99)},
    }));
    const updated = try registry.register(.{ .handle = 1, .hashes = &.{@splat(200)} });
    try std.testing.expect(!registry.current(previous) and registry.current(updated));
    try std.testing.expect(registry.remove(2));
    _ = try registry.register(.{ .handle = 99, .hashes = &.{@splat(99)} });
    try std.testing.expect(registry.current(updated));
}

test "incoming routes: exhaustion clear idempotence and forged tickets never revive owners" {
    var registry: Registry = .{};
    const old = try registry.register(.{ .handle = 1, .hashes = &.{@splat(1)} });
    try std.testing.expectEqualDeep(old, try registry.set_ready(1, true));
    registry.generation = std.math.maxInt(u64);
    try std.testing.expectEqualDeep(old, try registry.register(.{
        .handle = 1,
        .hashes = &.{@splat(1)},
    }));
    try std.testing.expectError(error.GenerationExhausted, registry.set_ready(1, false));
    try std.testing.expect(registry.current(old));
    try std.testing.expect(!registry.current(.{ .index = 255, .generation = 1, .handle = 1 }));
    try std.testing.expect(!registry.current(.{ .index = 0, .generation = 1, .handle = 0 }));
    registry.clear();
    try std.testing.expect(!registry.current(old));
    try std.testing.expectError(error.GenerationExhausted, registry.register(.{
        .handle = 1,
        .hashes = &.{@splat(1)},
    }));
    try std.testing.expect(!registry.remove(0));
    try std.testing.expectError(error.InvalidHandle, registry.set_ready(1, true));
}

test "incoming routes: changing an existing owner cannot steal an identity" {
    var registry: Registry = .{};
    const first = try registry.register(.{ .handle = 1, .hashes = &.{@splat(1)} });
    const second = try registry.register(.{ .handle = 2, .hashes = &.{@splat(2)} });
    const generation = registry.generation;
    try std.testing.expectError(error.DuplicateIncomingHash, registry.register(.{
        .handle = 1,
        .hashes = &.{ @splat(1), @splat(2) },
    }));
    try std.testing.expectEqual(generation, registry.generation);
    try std.testing.expect(registry.current(first) and registry.current(second));
    const borrowed = registry.view()[first.index].hashes[0..1];
    _ = try registry.register(.{ .handle = 1, .hashes = borrowed, .ready = false });
    try std.testing.expect(!registry.current(first));
    _ = try registry.set_ready(1, true);
    try std.testing.expectEqual(@as(u32, 1), registry.lookup(@splat(1)).?.handle);
    try std.testing.expect(registry.current(second));
}
