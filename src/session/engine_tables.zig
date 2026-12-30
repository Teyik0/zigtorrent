const std = @import("std");
const lazy_memory = @import("../io/lazy_memory.zig");
const torrent_queue = @import("queue.zig");
const check_queue = @import("check_queue.zig");
const transfer_rates = @import("transfer_rates.zig");
const incoming_routes = @import("incoming_routes.zig");
const incoming_tcp = @import("incoming_tcp.zig");
const encryption_slots_max = @import("incoming_listener.zig").encryption_slots_max;
const EncryptionSlot = @import("../net/mse/duplex.zig").Slot;
const dht_torrents = @import("../dht/torrents.zig");
const local_data = @import("../torrent_hints/local_data.zig");

pub const transfers_capacity_max = torrent_queue.entries_capacity_max;
pub const routes_per_active = 2;
pub const dht_torrents_per_slot = 2;
pub const handle_buckets_per_slot = 2;

pub const Options = struct {
    slots: u32,
    active: u32,

    pub fn validate(self: Options) !void {
        if (self.slots == 0 or self.slots > transfers_capacity_max)
            return error.InvalidEngineRequest;
        if (self.active == 0 or self.active > self.slots) return error.InvalidEngineRequest;
    }

    fn routes(self: Options) usize {
        return @as(usize, self.active) * routes_per_active;
    }

    fn dht(self: Options) usize {
        return @as(usize, self.slots) * dht_torrents_per_slot;
    }

    pub fn handle_buckets(self: Options) usize {
        const wanted = @as(usize, self.slots) * handle_buckets_per_slot;
        return std.math.ceilPowerOfTwoAssert(usize, wanted);
    }
};

pub const Tables = struct {
    order_handles: []u32 = &.{},
    queue_candidates: []torrent_queue.Candidate = &.{},
    queue_slots: []u32 = &.{},
    queue_positions: []i32 = &.{},
    queue_decisions: []torrent_queue.Decision = &.{},
    queue_order: []torrent_queue.Index = &.{},
    queue_announces: []torrent_queue.Announces = &.{},
    check_entries: []check_queue.Entry = &.{},
    check_handles: []u32 = &.{},
    rate_buckets: [][2]transfer_rates.Bucket = &.{},
    route_entries: []incoming_routes.Entry = &.{},
    route_queues: []incoming_tcp.Queue = &.{},
    route_pending: []incoming_tcp.Accepted = &.{},
    encryption_slots: []EncryptionSlot = &.{},
    dht_torrents: []dht_torrents.Slot = &.{},
    similar_known: []local_data.Known = &.{},
    similar_handles: []u32 = &.{},
    similar_found: []local_data.Match = &.{},
    handle_buckets: []u32 = &.{},

    pub fn init(allocator: std.mem.Allocator, options: Options) !Tables {
        try options.validate();
        const slots: usize = options.slots;
        var result: Tables = .{};
        errdefer result.deinit(allocator);
        result.order_handles = try lazy_memory.alloc(allocator, u32, slots);
        result.queue_candidates = try lazy_memory.alloc(allocator, torrent_queue.Candidate, slots);
        result.queue_slots = try lazy_memory.alloc(allocator, u32, slots);
        result.queue_positions = try lazy_memory.alloc(allocator, i32, slots);
        result.queue_decisions = try lazy_memory.alloc(allocator, torrent_queue.Decision, slots);
        result.queue_order = try lazy_memory.alloc(allocator, torrent_queue.Index, slots);
        result.queue_announces = try lazy_memory.alloc(allocator, torrent_queue.Announces, slots);
        result.check_entries = try lazy_memory.alloc(allocator, check_queue.Entry, slots);
        result.check_handles = try lazy_memory.alloc(allocator, u32, slots);
        result.rate_buckets = try lazy_memory.alloc(allocator, [2]transfer_rates.Bucket, slots + 1);
        result.route_entries = try lazy_memory.alloc(allocator, incoming_routes.Entry, options.routes());
        result.route_queues = try lazy_memory.alloc(allocator, incoming_tcp.Queue, options.routes());
        result.route_pending = try lazy_memory.alloc(
            allocator,
            incoming_tcp.Accepted,
            options.routes() * incoming_tcp.burst_max,
        );
        result.encryption_slots = try lazy_memory.alloc_zeroed(
            allocator,
            EncryptionSlot,
            encryption_slots_max,
        );
        result.dht_torrents = try lazy_memory.alloc(allocator, dht_torrents.Slot, options.dht());
        result.similar_known = try lazy_memory.alloc(allocator, local_data.Known, slots);
        result.similar_handles = try lazy_memory.alloc(allocator, u32, slots);
        result.similar_found = try lazy_memory.alloc(allocator, local_data.Match, slots);
        result.handle_buckets = try lazy_memory.alloc_zeroed(
            allocator,
            u32,
            options.handle_buckets(),
        );
        return result;
    }

    pub fn deinit(self: *Tables, allocator: std.mem.Allocator) void {
        inline for (@typeInfo(Tables).@"struct".field_names) |name| {
            const slice = @field(self, name);
            if (slice.len != 0) lazy_memory.free(allocator, slice);
        }
        self.* = .{};
    }

    pub fn bytes_required(options: Options) usize {
        const slots: usize = options.slots;
        const per_slot = @sizeOf(u32) * 4 + @sizeOf(i32) + @sizeOf(torrent_queue.Candidate) +
            @sizeOf(torrent_queue.Decision) + @sizeOf(torrent_queue.Index) +
            @sizeOf(torrent_queue.Announces) +
            @sizeOf(check_queue.Entry) + @sizeOf([2]transfer_rates.Bucket) +
            @sizeOf(local_data.Known) + @sizeOf(local_data.Match) +
            dht_torrents_per_slot * @sizeOf(dht_torrents.Slot);
        const per_route = @sizeOf(incoming_routes.Entry) + @sizeOf(incoming_tcp.Queue) +
            incoming_tcp.burst_max * @sizeOf(incoming_tcp.Accepted);
        return slots * per_slot + @sizeOf([2]transfer_rates.Bucket) +
            encryption_slots_max * @sizeOf(EncryptionSlot) +
            options.routes() * per_route + options.handle_buckets() * @sizeOf(u32);
    }
};

test "engine tables: startup tables scale with loaded and active slots" {
    const allocator = std.testing.allocator;
    var tables = try Tables.init(allocator, .{ .slots = 600, .active = 8 });
    defer tables.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 600), tables.order_handles.len);
    try std.testing.expectEqual(@as(usize, 601), tables.rate_buckets.len);
    try std.testing.expectEqual(@as(usize, 16), tables.route_queues.len);
    try std.testing.expectEqual(@as(usize, encryption_slots_max), tables.encryption_slots.len);
    for (tables.encryption_slots) |*slot| try std.testing.expect(!slot.used.load(.acquire));
    try std.testing.expectEqual(@as(usize, 1200), tables.dht_torrents.len);
    try std.testing.expectEqual(@as(usize, 2048), tables.handle_buckets.len);
    for (tables.handle_buckets) |bucket| try std.testing.expectEqual(@as(u32, 0), bucket);
    try std.testing.expect(Tables.bytes_required(.{ .slots = 600, .active = 8 }) > 600 * 64);
}

test "engine tables: hostile capacities are rejected before allocation" {
    const allocator = std.testing.allocator;
    try std.testing.expectError(error.InvalidEngineRequest, Tables.init(allocator, .{
        .slots = transfers_capacity_max + 1,
        .active = 1,
    }));
    try std.testing.expectError(error.InvalidEngineRequest, Tables.init(allocator, .{
        .slots = 4,
        .active = 5,
    }));
    try std.testing.expectError(error.InvalidEngineRequest, Tables.init(allocator, .{
        .slots = 4,
        .active = 0,
    }));
}
