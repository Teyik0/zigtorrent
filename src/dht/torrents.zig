const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const message = @import("message.zig");

pub const torrents_max = 64;
pub const torrents_capacity_max = 8192;
pub const announce_interval_ms_default: u32 = 15 * std.time.ms_per_min;
pub const announce_interval_ms_min: u32 = 1000;
pub const retry_interval_ms: u32 = 5000;
pub const Family = enum(u1) { ip4, ip6 };
pub const families_len = 2;
pub const Sink = struct {
    context: *anyopaque,
    deliver: *const fn (context: *anyopaque, io: Io, address: Io.net.IpAddress) void,
};
pub const Registration = struct {
    info_hash: [20]u8,
    port: u16,
    implied_port: bool = false,
    seed: bool = false,
    announce: bool = true,
    sink: ?Sink = null,
};
pub const Handle = struct { index: u16, generation: u32 };
pub const Update = struct {
    port: ?u16 = null,
    implied_port: ?bool = null,
    seed: ?bool = null,
    announce: ?bool = null,
};
pub const Stats = struct {
    lookups: u32 = 0,
    lookups_failed: u32 = 0,
    responders: u32 = 0,
    announces_sent: u32 = 0,
    announces_acknowledged: u32 = 0,
    peers_found: u32 = 0,
    in_flight: bool = false,
};
pub const Claim = struct {
    handle: Handle,
    info_hash: [20]u8,
    port: u16,
    implied_port: bool,
    seed: bool,
    announce: bool,
};
pub const Completion = struct {
    family: Family,
    handle: Handle,
    now_ms: u64,
    responders: u16,
    announces_sent: u8,
    announces_acknowledged: u8,
};
pub const Due = struct { family: Family, now_ms: u64 };

pub const Slot = struct {
    active: bool = false,
    generation: u32 = 0,
    registration: Registration = undefined,
    next_ms: [families_len]u64 = @splat(0),
    in_flight: [families_len]bool = @splat(false),
    stats: Stats = .{},
};

pub const Registry = struct {
    mutex: Io.Mutex = .init,
    slots_inline: [torrents_max]Slot = @splat(.{}),
    slots_attached: []Slot = &.{},
    generation_next: u32 = 1,
    limit: u16 = torrents_max,
    used: u16 = 0,

    pub fn attach(self: *Registry, storage: []Slot) void {
        std.debug.assert(storage.len <= torrents_capacity_max);
        self.slots_attached = storage;
        self.limit = @intCast(@max(storage.len, torrents_max));
        self.used = 0;
    }

    fn capacity_slots(self: *Registry) []Slot {
        if (self.slots_attached.len != 0) return self.slots_attached;
        return &self.slots_inline;
    }

    fn slots(self: *Registry) []Slot {
        return self.capacity_slots()[0..self.used];
    }

    fn registered_locked(self: *Registry) u16 {
        var count: u16 = 0;
        for (self.slots()) |*slot| count += @intFromBool(slot.active);
        return count;
    }

    pub fn add(self: *Registry, io: Io, registration: Registration) !Handle {
        if (registration.port == 0 and !registration.implied_port) return error.InvalidPort;
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        var free: ?u16 = null;
        var count: u16 = 0;
        for (self.slots(), 0..) |*slot, index| {
            if (!slot.active) {
                if (free == null) free = @intCast(index);
                continue;
            }
            count += 1;
            if (std.mem.eql(u8, &slot.registration.info_hash, &registration.info_hash))
                return error.DhtTorrentAlreadyRegistered;
        }
        if (count >= self.limit) return error.TooManyDhtTorrents;
        const extended = free == null and self.used < self.capacity_slots().len;
        const index = free orelse if (extended) self.used else return error.TooManyDhtTorrents;
        if (self.generation_next == std.math.maxInt(u32)) return error.GenerationExhausted;
        const generation = self.generation_next;
        self.generation_next += 1;
        if (extended) self.used += 1;
        self.slots()[index] = .{
            .active = true,
            .generation = generation,
            .registration = registration,
        };
        return .{ .index = index, .generation = generation };
    }

    pub fn remove(self: *Registry, io: Io, handle: Handle) !void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const slot = try self.slot_for(handle);
        slot.active = false;
        slot.registration.sink = null;
    }

    pub fn update(self: *Registry, io: Io, handle: Handle, change: Update) !void {
        if (change.port) |port| if (port == 0) return error.InvalidPort;
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const slot = try self.slot_for(handle);
        if (change.port) |port| slot.registration.port = port;
        if (change.implied_port) |implied| slot.registration.implied_port = implied;
        if (change.seed) |seed| slot.registration.seed = seed;
        if (change.announce) |announce| slot.registration.announce = announce;
    }

    pub fn request_announce(self: *Registry, io: Io, handle: Handle) !void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const slot = try self.slot_for(handle);
        slot.next_ms = @splat(0);
    }

    pub fn stats(self: *Registry, io: Io, handle: Handle) !Stats {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const slot = try self.slot_for(handle);
        var result = slot.stats;
        result.in_flight = slot.in_flight[0] or slot.in_flight[1];
        return result;
    }

    pub fn registered(self: *Registry, io: Io) u16 {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return self.registered_locked();
    }

    pub fn claim_due(self: *Registry, io: Io, due: Due) ?Claim {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const family = @backingInt(due.family);
        const all = self.slots();
        var selected: ?usize = null;
        for (all, 0..) |*slot, index| {
            if (!slot.active or slot.in_flight[family]) continue;
            if (slot.next_ms[family] > due.now_ms) continue;
            if (selected) |previous| {
                if (all[previous].next_ms[family] <= slot.next_ms[family]) continue;
            }
            selected = index;
        }
        const index = selected orelse return null;
        const slot = &all[index];
        slot.in_flight[family] = true;
        slot.stats.lookups +|= 1;
        const registration = slot.registration;
        return .{
            .handle = .{ .index = @intCast(index), .generation = slot.generation },
            .info_hash = registration.info_hash,
            .port = registration.port,
            .implied_port = registration.implied_port,
            .seed = registration.seed,
            .announce = registration.announce,
        };
    }

    pub fn defer_claim(self: *Registry, io: Io, family: Family, handle: Handle, next_ms: u64) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const slot = self.slot_for(handle) catch return;
        slot.in_flight[@backingInt(family)] = false;
        slot.next_ms[@backingInt(family)] = next_ms;
        slot.stats.lookups -|= 1;
    }

    pub fn deliver(self: *Registry, io: Io, handle: Handle, address: Io.net.IpAddress) void {
        message.validate_address(address) catch return;
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const slot = self.slot_for(handle) catch return;
        slot.stats.peers_found +|= 1;
        const sink = slot.registration.sink orelse return;
        sink.deliver(sink.context, io, address);
    }

    pub fn complete(self: *Registry, io: Io, completion: Completion, interval_ms: u32) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const slot = self.slot_for(completion.handle) catch return;
        const family = @backingInt(completion.family);
        slot.in_flight[family] = false;
        const failed = completion.responders == 0;
        const wait_ms = if (failed) @min(interval_ms, retry_interval_ms) else interval_ms;
        slot.next_ms[family] = completion.now_ms +| wait_ms;
        slot.stats.lookups_failed +|= @intFromBool(failed);
        slot.stats.responders +|= completion.responders;
        slot.stats.announces_sent +|= completion.announces_sent;
        slot.stats.announces_acknowledged +|= completion.announces_acknowledged;
    }

    fn slot_for(self: *Registry, handle: Handle) !*Slot {
        const all = self.slots();
        if (handle.index >= all.len) return error.InvalidDhtTorrent;
        const slot = &all[handle.index];
        if (!slot.active or slot.generation != handle.generation) return error.InvalidDhtTorrent;
        return slot;
    }
};

const TestSink = struct {
    addresses: [8]Io.net.IpAddress = undefined,
    len: usize = 0,

    fn deliver(context: *anyopaque, _: Io, address: Io.net.IpAddress) void {
        const self: *TestSink = @ptrCast(@alignCast(context));
        if (self.len == self.addresses.len) return;
        self.addresses[self.len] = address;
        self.len += 1;
    }

    fn sink(self: *TestSink) Sink {
        return .{ .context = self, .deliver = deliver };
    }
};

test "DHT torrents: registration bounds duplicates stale handles and limits" {
    const io = testing_io;
    var registry: Registry = .{ .limit = 2 };
    const first = try registry.add(io, .{ .info_hash = @splat(1), .port = 6881 });
    try std.testing.expectError(
        error.DhtTorrentAlreadyRegistered,
        registry.add(io, .{ .info_hash = @splat(1), .port = 6881 }),
    );
    try std.testing.expectError(
        error.InvalidPort,
        registry.add(io, .{ .info_hash = @splat(2), .port = 0 }),
    );
    _ = try registry.add(io, .{ .info_hash = @splat(2), .port = 0, .implied_port = true });
    try std.testing.expectError(
        error.TooManyDhtTorrents,
        registry.add(io, .{ .info_hash = @splat(3), .port = 1 }),
    );
    try registry.remove(io, first);
    try std.testing.expectError(error.InvalidDhtTorrent, registry.remove(io, first));
    try std.testing.expectError(error.InvalidDhtTorrent, registry.stats(io, first));
    const reused = try registry.add(io, .{ .info_hash = @splat(3), .port = 1 });
    try std.testing.expectEqual(first.index, reused.index);
    try std.testing.expect(first.generation != reused.generation);
    const forged: Handle = .{ .index = torrents_max, .generation = 1 };
    try std.testing.expectError(error.InvalidDhtTorrent, registry.request_announce(io, forged));
}

test "DHT torrents: claims are per family scheduled and delivery stops after removal" {
    const io = testing_io;
    var registry: Registry = .{};
    var sink: TestSink = .{};
    const handle = try registry.add(io, .{
        .info_hash = @splat(9),
        .port = 7000,
        .sink = sink.sink(),
    });
    const claim = registry.claim_due(io, .{ .family = .ip4, .now_ms = 10 });
    try std.testing.expect(claim != null);
    try std.testing.expect(registry.claim_due(io, .{ .family = .ip4, .now_ms = 10 }) == null);
    try std.testing.expect(registry.claim_due(io, .{ .family = .ip6, .now_ms = 10 }) != null);
    registry.deliver(io, handle, .{ .ip4 = .loopback(6000) });
    registry.deliver(io, handle, .{ .ip4 = .loopback(0) });
    try std.testing.expectEqual(@as(usize, 1), sink.len);
    registry.complete(io, .{
        .family = .ip4,
        .handle = handle,
        .now_ms = 10,
        .responders = 3,
        .announces_sent = 2,
        .announces_acknowledged = 1,
    }, 1000);
    try std.testing.expect(registry.claim_due(io, .{ .family = .ip4, .now_ms = 1009 }) == null);
    try registry.request_announce(io, handle);
    try registry.update(io, handle, .{ .announce = false, .seed = true });
    const refreshed = registry.claim_due(io, .{ .family = .ip4, .now_ms = 11 }).?;
    try std.testing.expect(!refreshed.announce and refreshed.seed);
    const stats = try registry.stats(io, handle);
    try std.testing.expectEqual(@as(u32, 3), stats.responders);
    try std.testing.expectEqual(@as(u32, 1), stats.announces_acknowledged);
    try std.testing.expect(stats.in_flight);
    try registry.remove(io, handle);
    registry.deliver(io, handle, .{ .ip4 = .loopback(6001) });
    try std.testing.expectEqual(@as(usize, 1), sink.len);
}

test "DHT torrents: failed lookups retry sooner than the announce interval" {
    const io = testing_io;
    var registry: Registry = .{};
    const handle = try registry.add(io, .{ .info_hash = @splat(4), .port = 1 });
    _ = registry.claim_due(io, .{ .family = .ip4, .now_ms = 0 });
    registry.complete(io, .{
        .family = .ip4,
        .handle = handle,
        .now_ms = 0,
        .responders = 0,
        .announces_sent = 0,
        .announces_acknowledged = 0,
    }, 60000);
    const due: Due = .{ .family = .ip4, .now_ms = retry_interval_ms };
    try std.testing.expect(registry.claim_due(io, due) != null);
    try std.testing.expectEqual(@as(u32, 1), (try registry.stats(io, handle)).lookups_failed);
}
