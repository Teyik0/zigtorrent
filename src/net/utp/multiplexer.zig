const std = @import("std");
const testing_io = @import("../../io/testing.zig").io();
const lazy_memory = @import("../../io/lazy_memory.zig");
const in_place = @import("../../io/in_place.zig");
const brief_lock = @import("../../io/brief_lock.zig");
const packet = @import("packet.zig");
const udp_share = @import("../udp_share.zig");
const connection_module = @import("connection.zig");
const address_policy = @import("address.zig");
const socket_mtu = @import("socket_mtu.zig");
const ip_filter = @import("../ip_filter.zig");
const ip_filter_controller = @import("../ip_filter_controller.zig");
const udp_relay = @import("../proxy/udp_relay.zig");
const Io = std.Io;

pub const queue_packets_max = 64;
pub const queue_packets_shared_max = 256;
pub const pending_timeout_us = 3000000;
pub const send_timeout_us_max = 100000;
pub const tombstone_replies_max = 64;
pub const solicited_max = 16;
pub const pending_per_source_max = 2;
pub const endpoints_capacity_max = 512;
pub const pending_capacity_max = 64;
pub const tombstones_capacity_max = 64;
pub const datagrams_capacity_max = endpoints_capacity_max * queue_packets_max;
const index_none: u16 = std.math.maxInt(u16);

pub const Capacity = struct {
    endpoints: u16,
    pending: u16,
    tombstones: u16,
    datagrams: u16,

    pub fn validate(self: Capacity) !void {
        if (self.endpoints == 0 or self.endpoints > endpoints_capacity_max)
            return error.InvalidUtpMuxCapacity;
        if (self.pending == 0 or self.pending > pending_capacity_max)
            return error.InvalidUtpMuxCapacity;
        if (self.tombstones == 0 or self.tombstones > tombstones_capacity_max)
            return error.InvalidUtpMuxCapacity;
        if (self.datagrams < queue_packets_max or self.datagrams > datagrams_capacity_max)
            return error.InvalidUtpMuxCapacity;
    }

    pub fn lookup_len(self: Capacity) usize {
        return std.math.ceilPowerOfTwoAssert(usize, @as(usize, self.endpoints) * 2);
    }

    pub fn endpoint_bytes() usize {
        return @sizeOf(Endpoint) + @sizeOf(u16) * 3;
    }

    pub fn region_bytes(self: Capacity) usize {
        return @as(usize, self.endpoints) * (@sizeOf(Endpoint) + @sizeOf(u16)) +
            self.lookup_len() * @sizeOf(u16) +
            @as(usize, self.pending) * @sizeOf(Pending) +
            @as(usize, self.tombstones) * @sizeOf(Tombstone) +
            @as(usize, self.datagrams) * (@sizeOf(Datagram) + @sizeOf(u16));
    }
};

pub const capacity_embedded: Capacity = .{
    .endpoints = 4,
    .pending = 2,
    .tombstones = 2,
    .datagrams = 4 * queue_packets_max,
};
pub const capacity_session: Capacity = .{
    .endpoints = 32,
    .pending = 16,
    .tombstones = 16,
    .datagrams = 32 * queue_packets_max / 2,
};

pub const Region = struct {
    endpoints: []Endpoint,
    pending: []Pending,
    tombstones: []Tombstone,
    datagrams: []Datagram,
    datagram_links: []u16,
    endpoints_free: []u16,
    lookup: []u16,

    pub fn capacity(self: Region) !Capacity {
        const lengths = [_]usize{
            self.endpoints.len,
            self.pending.len,
            self.tombstones.len,
            self.datagrams.len,
        };
        for (lengths) |length| {
            if (length > datagrams_capacity_max) return error.InvalidUtpMuxRegion;
        }
        const result: Capacity = .{
            .endpoints = @intCast(self.endpoints.len),
            .pending = @intCast(self.pending.len),
            .tombstones = @intCast(self.tombstones.len),
            .datagrams = @intCast(self.datagrams.len),
        };
        result.validate() catch return error.InvalidUtpMuxRegion;
        if (self.datagram_links.len != self.datagrams.len or
            self.endpoints_free.len != self.endpoints.len or
            self.lookup.len != result.lookup_len()) return error.InvalidUtpMuxRegion;
        return result;
    }
};

pub fn Storage(comptime capacity: Capacity) type {
    comptime capacity.validate() catch @compileError("invalid uTP multiplexer capacity");
    return struct {
        const Self = @This();
        endpoints: [capacity.endpoints]Endpoint = undefined,
        pending: [capacity.pending]Pending = undefined,
        tombstones: [capacity.tombstones]Tombstone = undefined,
        datagrams: [capacity.datagrams]Datagram = undefined,
        datagram_links: [capacity.datagrams]u16 = undefined,
        endpoints_free: [capacity.endpoints]u16 = undefined,
        lookup: [capacity.lookup_len()]u16 = undefined,

        pub fn region(self: *Self) Region {
            return .{
                .endpoints = &self.endpoints,
                .pending = &self.pending,
                .tombstones = &self.tombstones,
                .datagrams = &self.datagrams,
                .datagram_links = &self.datagram_links,
                .endpoints_free = &self.endpoints_free,
                .lookup = &self.lookup,
            };
        }
    };
}

pub const HeapStorage = struct {
    region: Region,

    pub fn init(allocator: std.mem.Allocator, capacity: Capacity) !HeapStorage {
        try capacity.validate();
        const endpoints = try lazy_memory.alloc(allocator, Endpoint, capacity.endpoints);
        errdefer lazy_memory.free(allocator, endpoints);
        const pending = try lazy_memory.alloc(allocator, Pending, capacity.pending);
        errdefer lazy_memory.free(allocator, pending);
        const tombstones = try lazy_memory.alloc(allocator, Tombstone, capacity.tombstones);
        errdefer lazy_memory.free(allocator, tombstones);
        const datagrams = try lazy_memory.alloc(allocator, Datagram, capacity.datagrams);
        errdefer lazy_memory.free(allocator, datagrams);
        const datagram_links = try lazy_memory.alloc(allocator, u16, capacity.datagrams);
        errdefer lazy_memory.free(allocator, datagram_links);
        const endpoints_free = try lazy_memory.alloc(allocator, u16, capacity.endpoints);
        errdefer lazy_memory.free(allocator, endpoints_free);
        const lookup = try lazy_memory.alloc(allocator, u16, capacity.lookup_len());
        return .{ .region = .{
            .endpoints = endpoints,
            .pending = pending,
            .tombstones = tombstones,
            .datagrams = datagrams,
            .datagram_links = datagram_links,
            .endpoints_free = endpoints_free,
            .lookup = lookup,
        } };
    }

    pub fn deinit(self: *HeapStorage, allocator: std.mem.Allocator) void {
        lazy_memory.free(allocator, self.region.lookup);
        lazy_memory.free(allocator, self.region.endpoints_free);
        lazy_memory.free(allocator, self.region.datagram_links);
        lazy_memory.free(allocator, self.region.datagrams);
        lazy_memory.free(allocator, self.region.tombstones);
        lazy_memory.free(allocator, self.region.pending);
        lazy_memory.free(allocator, self.region.endpoints);
        self.* = undefined;
    }
};

pub const Retire = struct { fin_sequence: u16, ack: []const u8, finish_us: u64 };
pub const InboundFilter = enum { open, solicited_only };
pub const PeerFilter = struct {
    context: *anyopaque,
    allows: *const fn (context: *anyopaque, io: Io, address: Io.net.IpAddress) bool,

    fn rejects(self: PeerFilter, io: Io, address: Io.net.IpAddress) bool {
        return !self.allows(self.context, io, address);
    }
};
pub const Relay = udp_relay.Relay;
pub const TuningSource = connection_module.TuningSource;
pub const DatagramSink = udp_share.Sink;
pub const Config = struct {
    tuning_source: ?*TuningSource = null,
    address: Io.net.IpAddress,
    finish_us: ?u64 = null,
    inbound_filter: InboundFilter = .open,
    peer_filter: ?PeerFilter = null,
    region: ?Region = null,
    relay: ?Relay = null,
    datagram_sink: ?DatagramSink = null,
};
pub const BoundOptions = struct {
    tuning_source: ?*TuningSource = null,
    finish_us: ?u64 = null,
    inbound_filter: InboundFilter = .open,
    peer_filter: ?PeerFilter = null,
    region: ?Region = null,
    relay: ?Relay = null,
    datagram_sink: ?DatagramSink = null,
};
const relayed_bytes_max = packet.packet_bytes_max + 1 + udp_relay.header_ip_bytes_max;
const Received = struct { source: Io.net.IpAddress, bytes: []const u8, trunc: bool };

pub fn controller_filter(controller: *ip_filter_controller.Controller) PeerFilter {
    return .{ .context = controller, .allows = controller_allows };
}

fn controller_allows(context: *anyopaque, io: Io, address: Io.net.IpAddress) bool {
    const controller: *ip_filter_controller.Controller = @ptrCast(@alignCast(context));
    return controller.allows(io, ip_filter.peer_address(address));
}
pub const Token = struct { index: u16, generation: u32 };
pub const Handle = struct { owner: *Multiplexer, index: u16, generation: u32 };
pub const Reassociate = struct {
    context: *anyopaque,
    run: *const fn (context: *anyopaque, io: Io) bool,
};
pub const Direction = enum { incoming, outgoing };
pub const CancelReason = enum { canceled, ip_address_blocked };
pub const OutgoingOptions = struct {
    address: Io.net.IpAddress,
    connection_id: u16,
    finish_us: u64,
};
pub const Initial = struct {
    socket: Io.net.Socket,
    address: Io.net.IpAddress,
    data: []const u8,
    path_mtu_enabled: bool = false,
    direction: Direction = .incoming,
    connection_id: u16 = 0,
    finish_us: ?u64 = null,
};
pub const Snapshot = struct {
    received: u64 = 0,
    received_bytes: u64 = 0,
    created: u64 = 0,
    accepted: u64 = 0,
    outgoing: u64 = 0,
    released: u64 = 0,
    expired: u64 = 0,
    malformed: u64 = 0,
    unknown: u64 = 0,
    ambiguous: u64 = 0,
    full: u64 = 0,
    queue_full: u64 = 0,
    pool_full: u64 = 0,
    duplicate_syn: u64 = 0,
    filtered: u64 = 0,
    filtered_peers: u64 = 0,
    network_errors: u64 = 0,
    tombstone_replies: u64 = 0,
    tombstones: u16 = 0,
    active: u16 = 0,
    pending: u16 = 0,
    queued: u32 = 0,
    endpoints_capacity: u16 = 0,
};
pub const Datagram = struct {
    bytes: [packet.packet_bytes_max]u8 = undefined,
    length: u16 = 0,

    fn set(self: *Datagram, source: []const u8) void {
        @memcpy(self.bytes[0..source.len], source);
        self.length = @intCast(source.len);
    }

    fn copy(self: *const Datagram, output: []u8) ![]const u8 {
        if (output.len < self.length) return error.BufferTooSmall;
        @memcpy(output[0..self.length], self.bytes[0..self.length]);
        return output[0..self.length];
    }
};
pub const Endpoint = struct {
    state: enum { free, accepted } = .free,
    generation: u32 = 0,
    address: Io.net.IpAddress = undefined,
    syn_id: u16 = 0,
    syn_sequence: u16 = 0,
    direction: Direction = .incoming,
    finish_us: ?u64 = null,
    initial: Datagram = .{},
    claimed: bool = false,
    cancel_reason: ?CancelReason = null,
    head: u16 = index_none,
    tail: u16 = index_none,
    count: u16 = 0,
    sending: bool = false,
    reading: bool = false,
    readable: Io.Condition = .init,
};
pub const Pending = struct {
    active: bool = false,
    generation: u32 = 0,
    address: Io.net.IpAddress = undefined,
    syn_id: u16 = 0,
    syn_sequence: u16 = 0,
    opened_us: u64 = 0,
    initial: Datagram = .{},
};
pub const Tombstone = struct {
    active: bool = false,
    address: Io.net.IpAddress = undefined,
    syn_id: u16 = 0,
    direction: Direction = .incoming,
    fin_sequence: u16 = 0,
    ack: [packet.header_bytes]u8 = undefined,
    finish_us: u64 = 0,
    next_reply_us: u64 = 0,
    replies: u8 = 0,
};
const Route = union(enum) { dropped, created: u16, queued: u16, reply: u16 };

const Solicited = struct {
    filter: InboundFilter = .open,
    addresses: [solicited_max]Io.net.IpAddress = undefined,
    len: u8 = 0,

    fn note(self: *Solicited, destination: Io.net.IpAddress) void {
        if (self.filter == .open) return;
        var removed: u8 = 0;
        if (self.position(destination)) |found| {
            removed = found;
        } else if (self.len < solicited_max) {
            self.len += 1;
            removed = self.len - 1;
        }
        std.mem.copyForwards(
            Io.net.IpAddress,
            self.addresses[removed .. self.len - 1],
            self.addresses[removed + 1 .. self.len],
        );
        self.addresses[self.len - 1] = destination;
    }

    fn permits(self: *const Solicited, source: Io.net.IpAddress) bool {
        if (self.filter == .open) return true;
        return self.position(source) != null;
    }

    fn position(self: *const Solicited, address: Io.net.IpAddress) ?u8 {
        for (self.addresses[0..self.len], 0..) |entry, index| {
            if (entry.eql(&address)) return @intCast(index);
        }
        return null;
    }
};
const Admission = enum { routed, malformed, blocked };
const Ingest = struct { address: Io.net.IpAddress, bytes: []const u8, now_us: u64 };

const Router = struct {
    entries: []Endpoint = &.{},
    pending: []Pending = &.{},
    tombstones: []Tombstone = &.{},
    datagrams: []Datagram = &.{},
    datagram_links: []u16 = &.{},
    endpoints_free: []u16 = &.{},
    lookup: []u16 = &.{},
    endpoints_free_len: u16 = 0,
    entries_fresh: u16 = 0,
    datagram_free: u16 = index_none,
    datagrams_free_len: u16 = 0,
    lookup_seed: u64 = 0,
    generation: u32 = 0,
    last_now_us: u64 = 0,
    counters: Snapshot = .{},

    fn bind(self: *Router, region: Region, lookup_seed: u64) !void {
        _ = try region.capacity();
        self.entries = region.endpoints;
        self.pending = region.pending;
        self.tombstones = region.tombstones;
        self.datagrams = region.datagrams;
        self.datagram_links = region.datagram_links;
        self.endpoints_free = region.endpoints_free;
        self.lookup = region.lookup;
        self.lookup_seed = lookup_seed;
        for (self.pending) |*entry| entry.* = .{};
        for (self.tombstones) |*entry| entry.* = .{};
        self.clear();
    }

    fn advance(self: *Router, current_us: u64) !void {
        if (current_us < self.last_now_us) return error.UtpClockBackwards;
        self.last_now_us = current_us;
        for (self.tombstones) |*entry| {
            if (entry.active and current_us >= entry.finish_us) entry.active = false;
        }
        for (self.pending) |*entry| {
            if (entry.active and current_us - entry.opened_us >= pending_timeout_us) {
                entry.active = false;
                self.counters.expired +|= 1;
            }
        }
    }

    fn next_deadline_us(self: *const Router, limit_us: u64) u64 {
        var deadline_us = limit_us;
        for (self.tombstones) |entry| {
            if (entry.active) deadline_us = @min(deadline_us, entry.finish_us);
        }
        for (self.pending) |entry| {
            if (entry.active) deadline_us = @min(deadline_us, entry.opened_us +| pending_timeout_us);
        }
        return deadline_us;
    }

    fn ingest(self: *Router, options: Ingest) !Route {
        try self.advance(options.now_us);
        self.counters.received +|= 1;
        self.counters.received_bytes +|= options.bytes.len;
        if (!address_policy.source_valid(options.address)) {
            self.counters.malformed +|= 1;
            return .dropped;
        }
        const decoded = packet.decode(options.bytes) catch {
            self.counters.malformed +|= 1;
            return .dropped;
        };
        if (decoded.kind == .syn) return self.route_syn(options, decoded);
        if (self.find(options.address, decoded.connection_id)) |index|
            return self.enqueue(index, options.bytes);
        if (self.route_tombstone(options, decoded)) |result| return result;
        self.counters.unknown +|= 1;
        return .dropped;
    }

    fn established(self: *const Router, address: Io.net.IpAddress, bytes: []const u8) bool {
        const decoded = packet.decode(bytes) catch return false;
        if (decoded.kind == .syn) return false;
        if (self.find(address, decoded.connection_id) != null) return true;
        for (self.tombstones) |entry| {
            if (entry.active and entry.address.eql(&address) and
                decoded.connection_id == receive_id(entry.syn_id, entry.direction)) return true;
        }
        return false;
    }

    fn route_syn(self: *Router, options: Ingest, decoded: packet.Packet) !Route {
        for (self.tombstones) |entry| {
            if (entry.active and entry.address.eql(&options.address) and
                ids_overlap(entry.syn_id, decoded.connection_id))
            {
                self.counters.ambiguous +|= 1;
                return .dropped;
            }
        }
        if (self.overlapping(options.address, decoded.connection_id)) |index| {
            const entry = &self.entries[index];
            if (entry.direction == .incoming and entry.syn_id == decoded.connection_id and
                entry.syn_sequence == decoded.seq_nr)
            {
                self.counters.duplicate_syn +|= 1;
                return self.enqueue(index, options.bytes);
            }
            self.counters.ambiguous +|= 1;
            return .dropped;
        }
        return self.enqueue_syn(options, decoded);
    }

    fn enqueue_syn(self: *Router, options: Ingest, decoded: packet.Packet) !Route {
        var free: ?u16 = null;
        var same_source: u16 = 0;
        for (self.pending, 0..) |*entry, index| {
            if (!entry.active) {
                if (free == null) free = @intCast(index);
                continue;
            }
            if (!entry.address.eql(&options.address)) continue;
            same_source += 1;
            if (entry.syn_id == decoded.connection_id and entry.syn_sequence == decoded.seq_nr) {
                self.counters.duplicate_syn +|= 1;
                return .dropped;
            }
            if (ids_overlap(entry.syn_id, decoded.connection_id)) {
                self.counters.ambiguous +|= 1;
                return .dropped;
            }
        }
        const index = free orelse {
            self.counters.full +|= 1;
            return .dropped;
        };
        if (same_source >= pending_per_source_max) {
            self.counters.full +|= 1;
            return .dropped;
        }
        if (self.generation == std.math.maxInt(u32)) return error.GenerationExhausted;
        self.generation += 1;
        const entry = &self.pending[index];
        entry.active = true;
        entry.generation = self.generation;
        entry.address = options.address;
        entry.syn_id = decoded.connection_id;
        entry.syn_sequence = decoded.seq_nr;
        entry.opened_us = options.now_us;
        entry.initial.set(options.bytes);
        self.counters.created +|= 1;
        return .{ .created = index };
    }

    fn route_tombstone(self: *Router, options: Ingest, decoded: packet.Packet) ?Route {
        for (self.tombstones, 0..) |*entry, index| {
            if (!entry.active or !entry.address.eql(&options.address) or
                decoded.connection_id != receive_id(entry.syn_id, entry.direction)) continue;
            if (decoded.kind != .fin or decoded.seq_nr != entry.fin_sequence or
                options.now_us < entry.next_reply_us or entry.replies == tombstone_replies_max)
                return .dropped;
            entry.replies += 1;
            entry.next_reply_us = options.now_us +| 1000;
            self.counters.tombstone_replies +|= 1;
            return .{ .reply = @intCast(index) };
        }
        return null;
    }

    fn retire(self: *Router, token: Token, options: Retire) !bool {
        const entry = try self.checked(token);
        try check_cancel_reason(entry.cancel_reason);
        if (options.ack.len != packet.header_bytes) return error.InvalidPayload;
        const ack = try packet.decode(options.ack);
        if (ack.kind != .state or ack.connection_id != send_id(entry.syn_id, entry.direction) or
            ack.ack_nr != options.fin_sequence) return error.InvalidPayload;
        if (options.finish_us <= self.last_now_us) return false;
        for (self.tombstones) |*record| {
            if (record.active) continue;
            record.* = .{
                .active = true,
                .address = entry.address,
                .syn_id = entry.syn_id,
                .direction = entry.direction,
                .fin_sequence = options.fin_sequence,
                .finish_us = options.finish_us,
            };
            @memcpy(&record.ack, options.ack);
            _ = self.release(token);
            return true;
        }
        return false;
    }

    fn enqueue(self: *Router, index: u16, bytes: []const u8) Route {
        const entry = &self.entries[index];
        if (entry.cancel_reason != null) return .dropped;
        if (entry.count >= self.queue_limit()) {
            self.counters.queue_full +|= 1;
            return .dropped;
        }
        const slot = self.datagram_free;
        if (slot == index_none) {
            self.counters.pool_full +|= 1;
            return .dropped;
        }
        self.datagram_free = self.datagram_links[slot];
        self.datagrams_free_len -= 1;
        self.datagrams[slot].set(bytes);
        self.datagram_links[slot] = index_none;
        if (entry.tail == index_none) {
            entry.head = slot;
        } else self.datagram_links[entry.tail] = slot;
        entry.tail = slot;
        entry.count += 1;
        return .{ .queued = index };
    }

    fn queue_limit(self: *const Router) usize {
        const share = self.datagrams.len / 8;
        return std.math.clamp(share, queue_packets_max, queue_packets_shared_max);
    }

    fn dequeue(self: *Router, entry: *Endpoint, output: []u8) ![]const u8 {
        std.debug.assert(entry.count != 0 and entry.head != index_none);
        const slot = entry.head;
        const result = try self.datagrams[slot].copy(output);
        self.unlink_head(entry);
        return result;
    }

    fn unlink_head(self: *Router, entry: *Endpoint) void {
        const slot = entry.head;
        entry.head = self.datagram_links[slot];
        if (entry.head == index_none) entry.tail = index_none;
        entry.count -= 1;
        self.datagram_links[slot] = self.datagram_free;
        self.datagram_free = slot;
        self.datagrams_free_len += 1;
    }

    fn drop_queue(self: *Router, entry: *Endpoint) void {
        while (entry.count != 0) self.unlink_head(entry);
        std.debug.assert(entry.head == index_none and entry.tail == index_none);
    }

    fn endpoint_available(self: *const Router) bool {
        return self.endpoints_free_len != 0 or self.entries_fresh < self.entries.len;
    }

    fn take_endpoint(self: *Router) ?u16 {
        if (self.endpoints_free_len != 0) {
            self.endpoints_free_len -= 1;
            const index = self.endpoints_free[self.endpoints_free_len];
            const entry = &self.entries[index];
            std.debug.assert(entry.state == .free and entry.count == 0);
            entry.sending = false;
            entry.reading = false;
            return index;
        }
        if (self.entries_fresh == self.entries.len) return null;
        const index = self.entries_fresh;
        self.entries[index] = .{};
        self.entries_fresh += 1;
        return index;
    }

    fn reserve_outgoing(self: *Router, options: OutgoingOptions, current_us: u64) !Token {
        try address_policy.validate_peer(options.address);
        if (options.finish_us <= current_us) return error.Timeout;
        try self.advance(current_us);
        try self.require_connection_ids(options.address, options.connection_id);
        if (self.generation == std.math.maxInt(u32)) return error.GenerationExhausted;
        const index = self.take_endpoint() orelse return error.UtpMuxFull;
        self.generation += 1;
        const entry = &self.entries[index];
        entry.state = .accepted;
        entry.direction = .outgoing;
        entry.generation = self.generation;
        entry.address = options.address;
        entry.syn_id = options.connection_id;
        entry.syn_sequence = 0;
        entry.finish_us = options.finish_us;
        entry.claimed = false;
        entry.cancel_reason = null;
        entry.initial.length = 0;
        self.lookup_insert(index);
        self.counters.outgoing +|= 1;
        return .{ .index = index, .generation = entry.generation };
    }

    fn require_connection_ids(self: *const Router, address: Io.net.IpAddress, id: u16) !void {
        if (self.overlapping(address, id) != null) return error.UtpConnectionCollision;
        for (self.pending) |entry| {
            if (entry.active and entry.address.eql(&address) and
                ids_overlap(entry.syn_id, id)) return error.UtpConnectionCollision;
        }
        for (self.tombstones) |entry| {
            if (entry.active and entry.address.eql(&address) and
                ids_overlap(entry.syn_id, id)) return error.UtpConnectionCollision;
        }
    }

    fn accept(self: *Router) ?Token {
        if (!self.endpoint_available()) return null;
        var selected: ?u16 = null;
        for (self.pending, 0..) |*entry, offset| {
            if (!entry.active) continue;
            if (selected == null or entry.generation < self.pending[selected.?].generation)
                selected = @intCast(offset);
        }
        const pending = &self.pending[selected orelse return null];
        const index = self.take_endpoint() orelse return null;
        const entry = &self.entries[index];
        entry.state = .accepted;
        entry.direction = .incoming;
        entry.finish_us = null;
        entry.claimed = false;
        entry.cancel_reason = null;
        entry.generation = pending.generation;
        entry.address = pending.address;
        entry.syn_id = pending.syn_id;
        entry.syn_sequence = pending.syn_sequence;
        entry.initial.set(pending.initial.bytes[0..pending.initial.length]);
        pending.active = false;
        self.lookup_insert(index);
        self.counters.accepted +|= 1;
        return .{ .index = index, .generation = entry.generation };
    }

    fn checked(self: *Router, token: Token) !*Endpoint {
        if (token.index >= self.entries_fresh) return error.StaleUtpHandle;
        const entry = &self.entries[token.index];
        if (entry.state != .accepted or entry.generation != token.generation)
            return error.StaleUtpHandle;
        return entry;
    }

    fn release(self: *Router, token: Token) bool {
        const entry = self.checked(token) catch return false;
        self.lookup_remove(token.index);
        self.drop_queue(entry);
        entry.state = .free;
        self.endpoints_free[self.endpoints_free_len] = token.index;
        self.endpoints_free_len += 1;
        self.counters.released +|= 1;
        return true;
    }

    fn cancel_peer(self: *Router, token: Token, reason: CancelReason) bool {
        const entry = self.checked(token) catch return false;
        if (entry.cancel_reason != null) return false;
        entry.cancel_reason = reason;
        self.drop_queue(entry);
        return true;
    }

    fn snapshot(self: *const Router) Snapshot {
        var result = self.counters;
        for (self.tombstones) |entry| result.tombstones += @intFromBool(entry.active);
        for (self.pending) |*entry| result.pending += @intFromBool(entry.active);
        result.endpoints_capacity = @intCast(self.entries.len);
        result.active = self.entries_fresh - self.endpoints_free_len;
        result.queued = @intCast(self.datagrams.len - self.datagrams_free_len);
        return result;
    }

    fn clear(self: *Router) void {
        for (self.pending) |*entry| entry.active = false;
        for (self.tombstones) |*entry| entry.active = false;
        @memset(self.lookup, index_none);
        self.entries_fresh = 0;
        self.endpoints_free_len = 0;
        const datagrams_len: u16 = @intCast(self.datagrams.len);
        for (self.datagram_links, 0..) |*link, offset| {
            const next: u16 = @intCast(offset + 1);
            link.* = if (next < datagrams_len) next else index_none;
        }
        self.datagram_free = if (datagrams_len == 0) index_none else 0;
        self.datagrams_free_len = datagrams_len;
    }

    fn overlapping(self: *const Router, address: Io.net.IpAddress, id: u16) ?u16 {
        for ([_]u16{ id -% 1, id, id +% 1, id +% 2 }) |candidate| {
            const index = self.find(address, candidate) orelse continue;
            if (ids_overlap(self.entries[index].syn_id, id)) return index;
        }
        return null;
    }

    fn lookup_home(self: *const Router, address: Io.net.IpAddress, receive: u16) usize {
        var hasher = std.hash.Wyhash.init(self.lookup_seed);
        switch (address) {
            .ip4 => |value| {
                hasher.update(&.{4});
                hasher.update(&value.bytes);
                hasher.update(std.mem.asBytes(&value.port));
            },
            .ip6 => |value| {
                hasher.update(&.{6});
                hasher.update(&value.bytes);
                hasher.update(std.mem.asBytes(&value.port));
            },
        }
        hasher.update(std.mem.asBytes(&receive));
        return @intCast(hasher.final() & (self.lookup.len - 1));
    }

    fn entry_home(self: *const Router, index: u16) usize {
        const entry = &self.entries[index];
        return self.lookup_home(entry.address, receive_id(entry.syn_id, entry.direction));
    }

    fn find(self: *const Router, address: Io.net.IpAddress, receive: u16) ?u16 {
        if (self.lookup.len == 0) return null;
        const mask = self.lookup.len - 1;
        var position = self.lookup_home(address, receive);
        for (0..self.lookup.len) |_| {
            const index = self.lookup[position];
            if (index == index_none) return null;
            const entry = &self.entries[index];
            if (entry.address.eql(&address) and
                receive_id(entry.syn_id, entry.direction) == receive) return index;
            position = (position + 1) & mask;
        }
        return null;
    }

    fn lookup_insert(self: *Router, index: u16) void {
        const mask = self.lookup.len - 1;
        var position = self.entry_home(index);
        for (0..self.lookup.len) |_| {
            if (self.lookup[position] == index_none) {
                self.lookup[position] = index;
                return;
            }
            position = (position + 1) & mask;
        }
        std.debug.panic("uTP multiplexer lookup table exceeded its endpoint bound", .{});
    }

    fn lookup_remove(self: *Router, index: u16) void {
        const mask = self.lookup.len - 1;
        var hole = self.entry_home(index);
        for (0..self.lookup.len) |_| {
            if (self.lookup[hole] == index) break;
            hole = (hole + 1) & mask;
        }
        std.debug.assert(self.lookup[hole] == index);
        var position = hole;
        for (0..self.lookup.len) |_| {
            position = (position + 1) & mask;
            const moved = self.lookup[position];
            if (moved == index_none) break;
            const home = self.entry_home(moved);
            if (((position -% home) & mask) >= ((position -% hole) & mask)) {
                self.lookup[hole] = moved;
                hole = position;
            }
        }
        self.lookup[hole] = index_none;
    }
};

pub const Multiplexer = struct {
    mutex: Io.Mutex = .init,
    accepted: Io.Condition = .init,
    idle: Io.Condition = .init,
    transmit_free: Io.Condition = .init,
    send_count: u16 = 0,
    read_count: u16 = 0,
    transmits: u16 = 0,
    probes_waiting: u16 = 0,
    probing: bool = false,
    path_mtu_enabled: bool = false,
    accepting: bool = false,
    draining: bool = false,
    socket: ?Io.net.Socket = null,
    task: ?Io.Future(void) = null,
    stop_requested: std.atomic.Value(bool) = .init(false),
    closed: bool = true,
    expired: bool = false,
    failure: ?anyerror = null,
    finish_us: ?u64 = null,
    solicited: Solicited = .{},
    peer_filter: ?PeerFilter = null,
    relay: ?Relay = null,
    datagram_sink: ?DatagramSink = null,
    reassociate: ?Reassociate = null,
    router: Router = .{},
    tuning_source: ?*TuningSource = null,
    embedded: Storage(capacity_embedded) = undefined,

    pub fn start(self: *Multiplexer, io: Io, config: Config) !void {
        self.mutex.lockUncancelable(io);
        const ready = self.require_idle();
        self.mutex.unlock(io);
        try ready;
        try address_policy.validate_listen(config.address);
        try validate_finish_us(try now_us(io), config.finish_us);
        const socket = try config.address.bind(io, .{
            .mode = .dgram,
            .protocol = .udp,
            .ip6_only = if (config.address == .ip6) true else null,
        });
        errdefer socket.close(io);
        try self.start_socket(io, socket, .{
            .tuning_source = config.tuning_source,
            .finish_us = config.finish_us,
            .inbound_filter = config.inbound_filter,
            .peer_filter = config.peer_filter,
            .region = config.region,
            .relay = config.relay,
            .datagram_sink = config.datagram_sink,
        });
    }

    pub fn start_bound(
        self: *Multiplexer,
        io: Io,
        socket: Io.net.Socket,
        finish_us: ?u64,
    ) !void {
        try self.start_socket(io, socket, .{ .finish_us = finish_us });
    }

    pub fn start_bound_options(
        self: *Multiplexer,
        io: Io,
        socket: Io.net.Socket,
        options: BoundOptions,
    ) !void {
        try self.start_socket(io, socket, options);
    }

    fn start_socket(
        self: *Multiplexer,
        io: Io,
        socket: Io.net.Socket,
        options: BoundOptions,
    ) !void {
        const finish_us = options.finish_us;
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        try self.require_idle();
        try address_policy.validate_listen(socket.address);
        if (options.relay) |relay| {
            if (!address_policy.same_family(relay.address, socket.address))
                return error.UtpAddressFamilyMismatch;
        }
        const current_us = try now_us(io);
        try validate_finish_us(current_us, finish_us);
        var seed: [8]u8 = undefined;
        io.random(&seed);
        try self.router.bind(
            options.region orelse self.embedded.region(),
            std.mem.readInt(u64, &seed, .little),
        );
        const path_mtu_enabled = if (options.relay == null)
            try socket_mtu.initialize(io, &socket)
        else
            false;
        socket_mtu.widen_receive_buffer(io, &socket);
        self.router.last_now_us = current_us;
        self.router.counters = .{};
        self.tuning_source = options.tuning_source;
        self.solicited = .{ .filter = options.inbound_filter };
        self.peer_filter = options.peer_filter;
        self.relay = options.relay;
        self.datagram_sink = options.datagram_sink;
        self.socket = socket;
        self.path_mtu_enabled = path_mtu_enabled;
        self.finish_us = finish_us;
        self.closed = false;
        self.expired = false;
        self.failure = null;
        self.stop_requested.store(false, .release);
        errdefer {
            self.socket = null;
            self.relay = null;
            self.closed = true;
        }
        self.task = try io.concurrent(run, .{ self, io, socket });
    }

    fn validate_finish_us(current_us: u64, finish_us: ?u64) !void {
        if (finish_us) |limit_us| {
            if (limit_us <= current_us or limit_us - current_us > 60000000)
                return error.InvalidTimeout;
        }
    }

    fn require_idle(self: *const Multiplexer) !void {
        if (self.socket != null or self.task != null) return error.UtpMuxAlreadyRunning;
        if (self.accepting or self.draining or self.read_count != 0 or
            self.send_count != 0 or self.transmits != 0 or self.probing) return error.UtpMuxBusy;
    }

    pub fn bound_socket(self: *Multiplexer, io: Io) !Io.net.Socket {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return self.socket orelse error.UtpMuxClosed;
    }

    pub fn address(self: *Multiplexer, io: Io) !Io.net.IpAddress {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const socket = self.socket orelse return error.UtpMuxClosed;
        return socket.address;
    }

    pub fn accept(self: *Multiplexer, io: Io, finish_us: u64) !Handle {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.accepting) return error.UtpMuxBusy;
        self.accepting = true;
        defer {
            self.accepting = false;
            self.idle.broadcast(io);
        }
        while (true) {
            const current_us = try now_us(io);
            if (current_us >= self.bounded_finish(finish_us)) return error.Timeout;
            try self.operational();
            try self.router.advance(current_us);
            if (self.router.accept()) |token| return .{
                .owner = self,
                .index = token.index,
                .generation = token.generation,
            };
            try self.accepted.waitTimeout(
                io,
                &self.mutex,
                deadline(self.bounded_finish(finish_us)),
            );
        }
    }

    pub fn inspect(self: *Multiplexer, handle: Handle, io: Io, output: []u8) !Initial {
        if (overlap(std.mem.asBytes(self), output)) return error.BufferOverlap;
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        try self.operational();
        const entry = try self.checked(handle);
        return .{
            .socket = self.socket orelse return error.UtpMuxClosed,
            .address = entry.address,
            .data = try entry.initial.copy(output),
            .path_mtu_enabled = self.path_mtu_enabled,
            .direction = entry.direction,
            .connection_id = entry.syn_id,
            .finish_us = entry.finish_us,
        };
    }

    pub fn reserve_outgoing(self: *Multiplexer, io: Io, options: OutgoingOptions) !Handle {
        try address_policy.validate_peer(options.address);
        self.mutex.lockUncancelable(io);
        const peer_filter = self.peer_filter;
        self.mutex.unlock(io);
        if (peer_filter) |filter| {
            if (filter.rejects(io, options.address)) return error.IpAddressBlocked;
        }
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        try self.operational();
        const socket = self.socket orelse return error.UtpMuxClosed;
        const relayed = self.relay != null;
        if (!relayed and !address_policy.same_family(socket.address, options.address))
            return error.UtpAddressFamilyMismatch;
        const current_us = try now_us(io);
        if (current_us >= self.bounded_finish(options.finish_us)) return error.Timeout;
        const token = try self.router.reserve_outgoing(options, current_us);
        return .{ .owner = self, .index = token.index, .generation = token.generation };
    }

    pub fn claim_outgoing(self: *Multiplexer, handle: Handle, io: Io) !Initial {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        try self.operational();
        const entry = try self.checked(handle);
        if (entry.direction != .outgoing) return error.InvalidUtpDirection;
        if (entry.claimed) return error.UtpDialClaimed;
        const socket = self.socket orelse return error.UtpMuxClosed;
        entry.claimed = true;
        return .{
            .socket = socket,
            .address = entry.address,
            .data = &.{},
            .path_mtu_enabled = self.path_mtu_enabled,
            .direction = entry.direction,
            .connection_id = entry.syn_id,
            .finish_us = entry.finish_us,
        };
    }

    pub fn check_peer(self: *Multiplexer, handle: Handle, io: Io) !void {
        brief_lock.lock_uncancelable(&self.mutex, io);
        defer self.mutex.unlock(io);
        _ = try self.checked(handle);
        try self.operational();
    }

    pub fn cancel_peer(
        self: *Multiplexer,
        handle: Handle,
        io: Io,
        reason: CancelReason,
    ) bool {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (handle.owner != self) return false;
        const changed = self.router.cancel_peer(.{
            .index = handle.index,
            .generation = handle.generation,
        }, reason);
        if (changed) {
            self.router.entries[handle.index].readable.broadcast(io);
            self.idle.broadcast(io);
            self.transmit_free.broadcast(io);
        }
        return changed;
    }

    pub fn receive(
        self: *Multiplexer,
        handle: Handle,
        io: Io,
        output: []u8,
        finish_us: u64,
    ) ![]const u8 {
        if (overlap(std.mem.asBytes(self), output)) return error.BufferOverlap;
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        try self.operational();
        const reader = try self.checked(handle);
        if (reader.reading) return error.UtpMuxBusy;
        reader.reading = true;
        self.read_count += 1;
        defer {
            if (self.owned(handle)) |entry| entry.reading = false;
            self.read_count -= 1;
            self.idle.broadcast(io);
        }
        while (true) {
            try self.operational();
            const entry = try self.checked(handle);
            const end_us = self.bounded_finish(@min(finish_us, entry.finish_us orelse finish_us));
            if (try now_us(io) >= end_us) return error.Timeout;
            if (entry.count != 0) return self.router.dequeue(entry, output);
            entry.readable.waitTimeout(
                io,
                &self.mutex,
                deadline(end_us),
            ) catch |err| {
                _ = try self.checked(handle);
                return err;
            };
        }
    }

    pub fn receive_queued(
        self: *Multiplexer,
        handle: Handle,
        io: Io,
        output: []u8,
    ) !?[]const u8 {
        if (overlap(std.mem.asBytes(self), output)) return error.BufferOverlap;
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        try self.operational();
        const entry = try self.checked(handle);
        if (entry.reading) return error.UtpMuxBusy;
        if (entry.count == 0) return null;
        return try self.router.dequeue(entry, output);
    }

    pub fn send(
        self: *Multiplexer,
        handle: Handle,
        io: Io,
        bytes: []const u8,
        finish_us: u64,
    ) !void {
        try self.send_peer(handle, io, .{ .bytes = bytes, .finish_us = finish_us });
    }

    pub fn send_probe(
        self: *Multiplexer,
        handle: Handle,
        io: Io,
        bytes: []const u8,
        finish_us: u64,
    ) !void {
        try self.send_peer(handle, io, .{ .bytes = bytes, .finish_us = finish_us, .probe = true });
    }

    const PeerSend = struct { bytes: []const u8, finish_us: u64, probe: bool = false };
    const TransmitWait = struct {
        finish_us: u64,
        peer: ?Handle = null,
        destination: ?*const Io.net.IpAddress = null,
        probe: bool = false,
    };
    const Admitted = struct { outgoing: Outgoing, relay: ?Relay };

    fn send_peer(self: *Multiplexer, handle: Handle, io: Io, options: PeerSend) !void {
        if (options.bytes.len > packet.packet_bytes_max) return error.PacketTooLarge;
        const admitted = try self.begin_transmit(handle, io, options);
        const outgoing = &admitted.outgoing;
        const result = deliver(io, &outgoing.socket, admitted.relay, .{
            .destination = &outgoing.address,
            .bytes = options.bytes,
            .timeout = deadline(outgoing.finish_us),
            .probe = options.probe,
        });
        return self.finish_transmit(handle, io, options.probe, result);
    }

    fn begin_transmit(self: *Multiplexer, handle: Handle, io: Io, options: PeerSend) !Admitted {
        brief_lock.lock_uncancelable(&self.mutex, io);
        defer self.mutex.unlock(io);
        const outgoing = try self.begin_send(handle, io, options.finish_us);
        errdefer self.end_send(handle, io);
        if (options.probe and !outgoing.path_mtu_enabled) return error.PathMtuUnsupported;
        return .{ .outgoing = outgoing, .relay = try self.enter_transmit(io, .{
            .finish_us = outgoing.finish_us,
            .peer = handle,
            .destination = &outgoing.address,
            .probe = options.probe,
        }) };
    }

    fn finish_transmit(
        self: *Multiplexer,
        handle: Handle,
        io: Io,
        probe: bool,
        result: anyerror!void,
    ) !void {
        brief_lock.lock_uncancelable(&self.mutex, io);
        defer self.mutex.unlock(io);
        self.leave_transmit(io, probe);
        self.end_send(handle, io);
        result catch |err| if (err == error.PathMtuRestoreFailed) {
            self.failure = err;
            self.stop_requested.store(true, .release);
            self.wake(io);
            return err;
        };
        _ = try self.checked(handle);
        try self.operational();
        return result;
    }

    fn transmit(
        self: *Multiplexer,
        io: Io,
        socket: *const Io.net.Socket,
        options: struct {
            destination: *const Io.net.IpAddress,
            bytes: []const u8,
            finish_us: u64,
        },
    ) !void {
        const relay = try self.acquire_transmit(io, .{
            .finish_us = options.finish_us,
            .destination = options.destination,
        });
        defer self.release_transmit(io, false);
        try deliver(io, socket, relay, .{
            .destination = options.destination,
            .bytes = options.bytes,
            .timeout = deadline(options.finish_us),
        });
    }

    fn deliver(
        io: Io,
        socket: *const Io.net.Socket,
        relay: ?Relay,
        options: socket_mtu.Send,
    ) !void {
        const active = relay orelse return socket_mtu.send(io, socket, options);
        var wrapped: [relayed_bytes_max]u8 = undefined;
        try socket_mtu.send(io, socket, .{
            .destination = &active.address,
            .bytes = try active.wrap_address(&wrapped, options.destination.*, options.bytes),
            .timeout = options.timeout,
        });
    }

    fn acquire_transmit(self: *Multiplexer, io: Io, options: TransmitWait) !?Relay {
        brief_lock.lock_uncancelable(&self.mutex, io);
        defer self.mutex.unlock(io);
        return self.enter_transmit(io, options);
    }

    fn release_transmit(self: *Multiplexer, io: Io, probe: bool) void {
        brief_lock.lock_uncancelable(&self.mutex, io);
        defer self.mutex.unlock(io);
        self.leave_transmit(io, probe);
    }

    fn enter_transmit(self: *Multiplexer, io: Io, options: TransmitWait) !?Relay {
        errdefer if (!self.probing) self.transmit_free.broadcast(io);
        if (options.probe) self.probes_waiting += 1;
        defer if (options.probe) {
            self.probes_waiting -= 1;
        };
        const end_us = self.bounded_finish(options.finish_us);
        while (self.transmit_blocked(options.probe)) {
            if (options.peer) |handle| _ = try self.checked(handle);
            try self.operational();
            if (try now_us(io) >= end_us) return error.Timeout;
            self.transmit_free.waitTimeout(io, &self.mutex, deadline(end_us)) catch |err| {
                if (options.peer) |handle| _ = try self.checked(handle);
                return err;
            };
        }
        if (options.peer) |handle| _ = try self.checked(handle);
        try self.operational();
        if (try now_us(io) >= end_us) return error.Timeout;
        if (options.destination) |destination| self.solicited.note(destination.*);
        if (options.probe) self.probing = true else self.transmits += 1;
        return self.relay;
    }

    fn transmit_blocked(self: *const Multiplexer, probe: bool) bool {
        if (self.probing) return true;
        return if (probe) self.transmits != 0 else self.probes_waiting != 0;
    }

    fn leave_transmit(self: *Multiplexer, io: Io, probe: bool) void {
        if (probe) self.probing = false else self.transmits -= 1;
        if (self.transmits == 0) self.transmit_free.broadcast(io);
    }

    const Outgoing = struct {
        socket: Io.net.Socket,
        address: Io.net.IpAddress,
        finish_us: u64,
        path_mtu_enabled: bool,
    };

    fn begin_send(self: *Multiplexer, handle: Handle, io: Io, finish_us: u64) !Outgoing {
        try self.operational();
        const entry = try self.checked(handle);
        if (entry.sending) return error.UtpMuxBusy;
        const current_us = try now_us(io);
        const requested_us = @min(finish_us, entry.finish_us orelse finish_us);
        const end_us = self.bounded_finish(@min(requested_us, current_us + send_timeout_us_max));
        if (end_us <= current_us) return error.Timeout;
        const socket = self.socket orelse return error.UtpMuxClosed;
        entry.sending = true;
        self.send_count += 1;
        return .{
            .socket = socket,
            .address = entry.address,
            .finish_us = end_us,
            .path_mtu_enabled = self.path_mtu_enabled,
        };
    }

    fn end_send(self: *Multiplexer, handle: Handle, io: Io) void {
        if (self.owned(handle)) |entry| entry.sending = false;
        self.send_count -= 1;
        self.idle.broadcast(io);
    }

    fn owned(self: *Multiplexer, handle: Handle) ?*Endpoint {
        return self.router.checked(.{
            .index = handle.index,
            .generation = handle.generation,
        }) catch null;
    }

    pub fn release(self: *Multiplexer, handle: Handle, io: Io) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (handle.owner != self) return;
        if (self.router.release(.{ .index = handle.index, .generation = handle.generation })) {
            self.router.entries[handle.index].readable.broadcast(io);
            self.accepted.broadcast(io);
        }
    }

    pub fn clear_lifetime(self: *Multiplexer, handle: Handle, io: Io) !void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        try self.operational();
        const entry = try self.checked(handle);
        entry.finish_us = null;
    }

    pub fn retire(self: *Multiplexer, handle: Handle, io: Io, options: Retire) !bool {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        try self.operational();
        const entry = try self.checked(handle);
        if (entry.sending or entry.reading) return error.UtpMuxBusy;
        try self.router.advance(try now_us(io));
        var bounded = options;
        bounded.finish_us = self.bounded_finish(@min(
            options.finish_us,
            self.router.last_now_us + 1500000,
        ));
        const result = try self.router.retire(.{
            .index = handle.index,
            .generation = handle.generation,
        }, bounded);
        if (result) {
            self.router.entries[handle.index].readable.broadcast(io);
            self.accepted.broadcast(io);
        }
        return result;
    }

    pub fn drain(self: *Multiplexer, io: Io) !void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.draining) return error.UtpMuxBusy;
        self.draining = true;
        defer {
            self.draining = false;
            self.idle.broadcast(io);
        }
        while (true) {
            try self.router.advance(try now_us(io));
            var finish_us: u64 = 0;
            for (self.router.tombstones) |entry| {
                if (entry.active) finish_us = @max(finish_us, entry.finish_us);
            }
            if (finish_us == 0) return;
            try self.operational();
            self.idle.waitTimeout(io, &self.mutex, deadline(finish_us)) catch |err| {
                if (err != error.Timeout) return err;
            };
        }
    }

    pub fn request_stop(self: *Multiplexer, io: Io) void {
        self.stop_requested.store(true, .release);
        self.mutex.lockUncancelable(io);
        self.wake(io);
        self.mutex.unlock(io);
    }

    pub fn stop(self: *Multiplexer, io: Io) !void {
        self.request_stop(io);
        if (self.task) |*task| task.cancel(io);
        self.task = null;
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        while (self.send_count != 0 or self.accepting or self.draining or self.read_count != 0)
            self.idle.waitUncancelable(io, &self.mutex);
        if (self.socket) |socket| socket.close(io);
        self.socket = null;
        self.relay = null;
        self.datagram_sink = null;
        self.path_mtu_enabled = false;
        self.closed = true;
        self.router.clear();
        self.wake(io);
        if (self.failure) |err| return err;
    }

    pub fn fail(self: *Multiplexer, io: Io, failure: anyerror) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.failure == null) self.failure = failure;
        self.stop_requested.store(true, .release);
        self.wake(io);
    }

    pub fn snapshot(self: *Multiplexer, io: Io) Snapshot {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return self.router.snapshot();
    }

    fn bounded_finish(self: *const Multiplexer, finish_us: u64) u64 {
        return if (self.finish_us) |limit| @min(finish_us, limit) else finish_us;
    }

    fn checked(self: *Multiplexer, handle: Handle) !*Endpoint {
        if (handle.owner != self) return error.StaleUtpHandle;
        const entry = try self.router.checked(.{
            .index = handle.index,
            .generation = handle.generation,
        });
        try check_cancel_reason(entry.cancel_reason);
        return entry;
    }

    fn operational(self: *const Multiplexer) !void {
        if (self.failure) |err| return err;
        if (self.expired) return error.Timeout;
        if (self.closed or self.socket == null or self.stop_requested.load(.acquire))
            return error.EndOfStream;
    }

    fn wake(self: *Multiplexer, io: Io) void {
        self.idle.broadcast(io);
        self.transmit_free.broadcast(io);
        self.accepted.broadcast(io);
        const fresh = self.router.entries[0..self.router.entries_fresh];
        for (fresh) |*entry| entry.readable.broadcast(io);
    }

    fn run(self: *Multiplexer, io: Io, socket: Io.net.Socket) void {
        self.run_loop(io, socket) catch |err| {
            self.mutex.lockUncancelable(io);
            const stopped = err == error.Canceled and self.stop_requested.load(.acquire);
            if (!stopped) self.failure = err;
            self.mutex.unlock(io);
        };
        self.mutex.lockUncancelable(io);
        self.closed = true;
        self.wake(io);
        self.mutex.unlock(io);
    }

    fn run_loop(self: *Multiplexer, io: Io, socket: Io.net.Socket) !void {
        var buffer: [relayed_bytes_max]u8 = undefined;
        const relay = self.relay;
        const incoming: []u8 = if (relay == null)
            buffer[0 .. packet.packet_bytes_max + 1]
        else
            &buffer;
        while (!self.stop_requested.load(.acquire)) {
            try io.checkCancel();
            try self.tick(io);
            const current_us = try now_us(io);
            if (self.finish_us) |finish_us| {
                if (current_us >= finish_us) {
                    self.mutex.lockUncancelable(io);
                    self.expired = true;
                    self.mutex.unlock(io);
                    return;
                }
            }
            const message = socket.receiveTimeout(
                io,
                incoming,
                self.receive_timeout(io, current_us),
            ) catch |err| {
                if (err == error.Timeout) {
                    try self.tick(io);
                    continue;
                }
                if (!network_failure(err)) return err;
                self.note_network_error(io);
                continue;
            };
            const received = try self.unwrap_relay(io, relay, message) orelse continue;
            if (self.forward_datagram(io, received)) continue;
            try self.dispatch(io, socket, received.source, received.bytes, received.trunc);
        }
    }

    fn forward_datagram(self: *Multiplexer, io: Io, received: Received) bool {
        const sink = self.datagram_sink orelse return false;
        if (!DatagramSink.claims(received.bytes)) return false;
        sink.deliver(sink.context, io, received.source, received.bytes, received.trunc);
        return true;
    }

    fn unwrap_relay(
        self: *Multiplexer,
        io: Io,
        relay: ?Relay,
        message: Io.net.IncomingMessage,
    ) !?Received {
        const active = relay orelse return .{
            .source = message.from,
            .bytes = message.data,
            .trunc = message.flags.trunc,
        };
        const datagram = active.unwrap(message.from, message.data) catch {
            _ = try self.route(io, message.from, message.data, .malformed);
            return null;
        };
        return .{
            .source = datagram.source,
            .bytes = datagram.payload,
            .trunc = message.flags.trunc or datagram.payload.len > packet.packet_bytes_max,
        };
    }

    fn receive_timeout(self: *Multiplexer, io: Io, current_us: u64) Io.Timeout {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const unbounded = std.math.maxInt(u64);
        const deadline_us = self.bounded_finish(self.router.next_deadline_us(unbounded));
        if (deadline_us == unbounded) return .none;
        return deadline(@max(deadline_us, current_us +| 1000));
    }

    fn tick(self: *Multiplexer, io: Io) !void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        try self.router.advance(try now_us(io));
    }

    fn dispatch(
        self: *Multiplexer,
        io: Io,
        socket: Io.net.Socket,
        source: Io.net.IpAddress,
        bytes: []const u8,
        trunc: bool,
    ) !void {
        const relayed = self.relay != null;
        const wrong_family = !relayed and !address_policy.same_family(source, socket.address);
        const admission: Admission = if (trunc or wrong_family)
            .malformed
        else if (self.rejects_syn(io, source, bytes))
            .blocked
        else
            .routed;
        const reply = try self.route(io, source, bytes, admission);
        if (reply) |entry| {
            if (self.stop_requested.load(.acquire)) return;
            const end_us = self.bounded_finish(@min(entry.finish_us, try now_us(io) + 1000));
            self.transmit(io, &socket, .{
                .destination = &entry.address,
                .bytes = &entry.ack,
                .finish_us = end_us,
            }) catch |err| {
                if (err == error.Canceled) return err;
                self.note_network_error(io);
            };
        }
    }

    fn rejects_syn(
        self: *const Multiplexer,
        io: Io,
        source: Io.net.IpAddress,
        bytes: []const u8,
    ) bool {
        const filter = self.peer_filter orelse return false;
        const decoded = packet.decode(bytes) catch return false;
        if (decoded.kind != .syn) return false;
        return filter.rejects(io, source);
    }

    fn route(
        self: *Multiplexer,
        io: Io,
        source: Io.net.IpAddress,
        bytes: []const u8,
        admission: Admission,
    ) !?Tombstone {
        brief_lock.lock_uncancelable(&self.mutex, io);
        defer self.mutex.unlock(io);
        if (admission != .routed) {
            try self.router.advance(try now_us(io));
            self.router.counters.received +|= 1;
            self.router.counters.received_bytes +|= bytes.len;
            if (admission == .blocked) {
                self.router.counters.filtered_peers +|= 1;
            } else {
                self.router.counters.malformed +|= 1;
            }
            return null;
        }
        if (!self.solicited.permits(source) and !self.router.established(source, bytes)) {
            try self.router.advance(try now_us(io));
            self.router.counters.received +|= 1;
            self.router.counters.received_bytes +|= bytes.len;
            self.router.counters.filtered +|= 1;
            return null;
        }
        switch (try self.router.ingest(.{
            .address = source,
            .bytes = bytes,
            .now_us = try now_us(io),
        })) {
            .dropped => {},
            .reply => |index| return self.router.tombstones[index],
            .created => self.accepted.broadcast(io),
            .queued => |index| self.router.entries[index].readable.broadcast(io),
        }
        return null;
    }

    fn note_network_error(self: *Multiplexer, io: Io) void {
        self.mutex.lockUncancelable(io);
        self.router.counters.network_errors +|= 1;
        self.mutex.unlock(io);
    }
};

fn check_cancel_reason(reason: ?CancelReason) !void {
    if (reason) |value| return switch (value) {
        .canceled => error.UtpPeerCanceled,
        .ip_address_blocked => error.IpAddressBlocked,
    };
}

fn receive_id(id: u16, direction: Direction) u16 {
    return if (direction == .incoming) id +% 1 else id;
}

fn send_id(id: u16, direction: Direction) u16 {
    return if (direction == .incoming) id else id +% 1;
}

fn ids_overlap(first: u16, second: u16) bool {
    return first == second or first +% 1 == second or second +% 1 == first;
}

fn overlap(first: []const u8, second: []const u8) bool {
    if (first.len == 0 or second.len == 0) return false;
    const a = @intFromPtr(first.ptr);
    const b = @intFromPtr(second.ptr);
    return if (a <= b) b - a < first.len else a - b < second.len;
}

fn network_failure(err: anyerror) bool {
    return switch (err) {
        error.ConnectionRefused,
        error.PortUnreachable,
        error.ConnectionResetByPeer,
        error.ConnectionAborted,
        error.NetworkDown,
        error.NetworkUnreachable,
        error.HostUnreachable,
        => true,
        else => false,
    };
}

test "uTP multiplexer: a Windows ICMP port-unreachable receive keeps the loop running" {
    try std.testing.expect(network_failure(error.PortUnreachable));
    try std.testing.expect(network_failure(error.ConnectionRefused));
    try std.testing.expect(!network_failure(error.Canceled));
    try std.testing.expect(!network_failure(error.Unexpected));
}

fn deadline(time_us: u64) Io.Timeout {
    return .{ .deadline = .{
        .clock = .awake,
        .raw = .fromNanoseconds(@as(i96, time_us) * 1000),
    } };
}

fn now_us(io: Io) !u64 {
    const value = @divTrunc(Io.Clock.awake.now(io).nanoseconds, 1000);
    if (value < 0 or value > std.math.maxInt(u64) - 60000000) return error.TimerOverflow;
    return @intCast(value);
}

fn test_packet(
    output: []u8,
    kind: packet.Kind,
    id: u16,
    sequence: u16,
    payload: []const u8,
) ![]const u8 {
    return packet.encode(.{
        .kind = kind,
        .connection_id = id,
        .seq_nr = sequence,
        .ack_nr = 0,
        .timestamp_us = 0,
        .timestamp_difference_us = 0,
        .window_size = 65536,
        .payload = payload,
    }, output);
}

const TestRouter = TestRouterType(capacity_embedded);

fn TestRouterType(comptime capacity: Capacity) type {
    return struct {
        const Self = @This();
        storage: Storage(capacity),
        router: Router,

        fn create() !*Self {
            const fixture = try std.testing.allocator.create(Self);
            fixture.router = .{};
            try fixture.router.bind(fixture.storage.region(), 0x5eed);
            return fixture;
        }

        fn destroy(self: *Self) void {
            std.testing.allocator.destroy(self);
        }
    };
}

fn test_queued(router: *const Router, entry: *const Endpoint, position: usize) []const u8 {
    var slot = entry.head;
    for (0..position) |_| slot = router.datagram_links[slot];
    const datagram = &router.datagrams[slot];
    return datagram.bytes[0..datagram.length];
}

fn test_add(router: *Router, address: Io.net.IpAddress, id: u16, time_us: u64) !Token {
    var bytes: [20]u8 = undefined;
    const route = try router.ingest(.{
        .address = address,
        .bytes = try test_packet(&bytes, .syn, id, 7, &.{}),
        .now_us = time_us,
    });
    try std.testing.expect(route == .created);
    return router.accept() orelse error.TestAcceptMissing;
}

test "uTP multiplexer: equal IDs on distinct endpoints isolate packets and reject foreign source" {
    const fixture = try TestRouter.create();
    defer fixture.destroy();
    const router = &fixture.router;
    const first: Io.net.IpAddress = .{ .ip4 = .loopback(1000) };
    const second: Io.net.IpAddress = .{ .ip4 = .loopback(1001) };
    const a = try test_add(router, first, 41, 1);
    const b = try test_add(router, second, 41, 2);
    var bytes: [64]u8 = undefined;
    const data = try test_packet(&bytes, .data, 42, 8, "first");
    const route = try router.ingest(.{ .address = first, .bytes = data, .now_us = 3 });
    try std.testing.expectEqual(a.index, route.queued);
    try std.testing.expectEqual(@as(u8, 1), (try router.checked(a)).count);
    try std.testing.expectEqual(@as(u8, 0), (try router.checked(b)).count);
    const other = try router.ingest(.{ .address = second, .bytes = data, .now_us = 4 });
    try std.testing.expectEqual(b.index, other.queued);
    const foreign: Io.net.IpAddress = .{ .ip4 = .loopback(1002) };
    try std.testing.expect(try router.ingest(.{
        .address = foreign,
        .bytes = data,
        .now_us = 5,
    }) == .dropped);
    const wrong = try test_packet(&bytes, .data, 41, 8, "wrong-id");
    try std.testing.expect(try router.ingest(.{
        .address = first,
        .bytes = wrong,
        .now_us = 6,
    }) == .dropped);
    try std.testing.expectEqual(@as(u64, 2), router.snapshot().unknown);
}

test "uTP multiplexer: wrapped IDs duplicate SYN and adjacent collisions remain unambiguous" {
    const fixture = try TestRouter.create();
    defer fixture.destroy();
    const router = &fixture.router;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(1000) };
    const first = try test_add(router, address, 65535, 1);
    var bytes: [64]u8 = undefined;
    const wrapped = try test_packet(&bytes, .data, 0, 8, "wrapped");
    try std.testing.expectEqual(first.index, (try router.ingest(.{
        .address = address,
        .bytes = wrapped,
        .now_us = 2,
    })).queued);
    for ([_]u16{ 0, 65534, 65535 }) |id| {
        try std.testing.expect(try router.ingest(.{
            .address = address,
            .bytes = try test_packet(&bytes, .syn, id, 9, &.{}),
            .now_us = 3,
        }) == .dropped);
    }
    const duplicate = try test_packet(&bytes, .syn, 65535, 7, &.{});
    try std.testing.expectEqual(first.index, (try router.ingest(.{
        .address = address,
        .bytes = duplicate,
        .now_us = 4,
    })).queued);
    _ = try test_add(router, address, 100, 5);
    for ([_]u16{ 200, 300, 400 }, 0..) |id, offset| {
        const route = try router.ingest(.{
            .address = address,
            .bytes = try test_packet(&bytes, .syn, id, 7, &.{}),
            .now_us = 6,
        });
        try std.testing.expect(route == if (offset < capacity_embedded.pending)
            @as(std.meta.Tag(Route), .created)
        else
            .dropped);
    }
    try std.testing.expectEqual(@as(u64, 3), router.snapshot().ambiguous);
    try std.testing.expectEqual(@as(u64, 1), router.snapshot().duplicate_syn);
    try std.testing.expectEqual(@as(u64, 1), router.snapshot().full);
}

test "uTP multiplexer: queue saturation preserves unread packets and recovers ring capacity" {
    const fixture = try TestRouter.create();
    defer fixture.destroy();
    const router = &fixture.router;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(1000) };
    const token = try test_add(router, address, 20, 1);
    var bytes: [64]u8 = undefined;
    for (0..queue_packets_max) |index| {
        const encoded = try test_packet(&bytes, .data, 21, @intCast(index), &.{@intCast(index)});
        try std.testing.expect(try router.ingest(.{
            .address = address,
            .bytes = encoded,
            .now_us = 2,
        }) == .queued);
    }
    try std.testing.expect(try router.ingest(.{
        .address = address,
        .bytes = try test_packet(&bytes, .data, 21, 99, "extra"),
        .now_us = 2,
    }) == .dropped);
    const entry = try router.checked(token);
    try std.testing.expectEqual(@as(u16, 64), entry.count);
    var output: [64]u8 = undefined;
    try std.testing.expectEqual(@as(u8, 0), (try router.dequeue(entry, &output))[20]);
    try std.testing.expect(try router.ingest(.{
        .address = address,
        .bytes = try test_packet(&bytes, .data, 21, 100, "recovered"),
        .now_us = 3,
    }) == .queued);
    try std.testing.expectEqualStrings("recovered", test_queued(router, entry, 63)[20..29]);
    try std.testing.expectEqual(@as(u64, 1), router.snapshot().queue_full);
    try std.testing.expectEqual(@as(u8, 1), (try router.dequeue(entry, &output))[20]);
}

test "uTP multiplexer: a larger datagram pool deepens each queue without letting one own it" {
    const Fixture = TestRouterType(.{
        .endpoints = 4,
        .pending = 2,
        .tombstones = 2,
        .datagrams = 2048,
    });
    const fixture = try Fixture.create();
    defer fixture.destroy();
    const router = &fixture.router;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(1000) };
    const token = try test_add(router, address, 20, 1);
    var bytes: [128]u8 = undefined;
    for (0..queue_packets_shared_max + 1) |index| {
        const route = try router.ingest(.{
            .address = address,
            .bytes = try test_packet(&bytes, .data, 21, @intCast(index), "x"),
            .now_us = 2,
        });
        try std.testing.expectEqual(index < queue_packets_shared_max, route == .queued);
    }
    const entry = try router.checked(token);
    try std.testing.expectEqual(@as(u16, queue_packets_shared_max), entry.count);
    try std.testing.expectEqual(@as(u64, 0), router.snapshot().pool_full);
    try std.testing.expectEqual(@as(u64, 1), router.snapshot().queue_full);
}

test "uTP multiplexer: pending expiry stale handles and generation exhaustion are explicit" {
    const fixture = try TestRouter.create();
    defer fixture.destroy();
    const router = &fixture.router;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(1000) };
    const first = try test_add(router, address, 20, 1);
    try std.testing.expect(router.release(first));
    const second = try test_add(router, address, 20, 2);
    try std.testing.expect(!router.release(first));
    try std.testing.expectError(error.StaleUtpHandle, router.checked(first));
    try std.testing.expectEqual(second.generation, (try router.checked(second)).generation);
    var bytes: [20]u8 = undefined;
    try std.testing.expect(try router.ingest(.{
        .address = .{ .ip4 = .loopback(1001) },
        .bytes = try test_packet(&bytes, .syn, 10, 7, &.{}),
        .now_us = 3,
    }) == .created);
    try router.advance(3 + pending_timeout_us);
    try std.testing.expectEqual(@as(u16, 1), router.snapshot().active);
    try std.testing.expectEqual(@as(u64, 1), router.snapshot().expired);
    try std.testing.expectError(error.UtpClockBackwards, router.advance(2));
    router.generation = std.math.maxInt(u32);
    try std.testing.expectError(error.GenerationExhausted, router.ingest(.{
        .address = .{ .ip4 = .loopback(1002) },
        .bytes = try test_packet(&bytes, .syn, 10, 7, &.{}),
        .now_us = 4 + pending_timeout_us,
    }));
}

test "uTP multiplexer: endpoints are prepared on first use and clear forgets them" {
    const fixture = try TestRouter.create();
    defer fixture.destroy();
    const router = &fixture.router;
    try std.testing.expectEqual(@as(u16, 0), router.entries_fresh);
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(1000) };
    const first = try test_add(router, address, 20, 1);
    const second = try test_add(router, address, 40, 2);
    try std.testing.expectEqual(@as(u16, 2), router.entries_fresh);
    try std.testing.expect(router.release(first));
    const third = try test_add(router, address, 60, 3);
    try std.testing.expectEqual(first.index, third.index);
    try std.testing.expectEqual(@as(u16, 2), router.entries_fresh);
    try std.testing.expectEqual(@as(u16, 2), router.snapshot().active);
    router.clear();
    try std.testing.expectEqual(@as(u16, 0), router.entries_fresh);
    try std.testing.expectError(error.StaleUtpHandle, router.checked(second));
    try std.testing.expect(!router.release(third));
    try std.testing.expectEqual(@as(u16, 0), router.snapshot().active);
}

test "uTP multiplexer: malformed and repeated pending SYN cannot extend admission lifetime" {
    const fixture = try TestRouter.create();
    defer fixture.destroy();
    const router = &fixture.router;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(1000) };
    var bytes: [20]u8 = undefined;
    const syn = try test_packet(&bytes, .syn, 10, 7, &.{});
    _ = try router.ingest(.{ .address = address, .bytes = syn, .now_us = 1 });
    _ = try router.ingest(.{ .address = address, .bytes = syn, .now_us = pending_timeout_us });
    try router.advance(pending_timeout_us + 1);
    try std.testing.expectEqual(@as(u16, 0), router.snapshot().active);
    for (0..syn.len) |length| {
        try std.testing.expect(try router.ingest(.{
            .address = address,
            .bytes = syn[0..length],
            .now_us = pending_timeout_us + 2,
        }) == .dropped);
    }
    try std.testing.expectEqual(@as(u64, 20), router.snapshot().malformed);
}

const Real = struct {
    const Runtime = @import("../../io/runtime.zig").Runtime;
    mux: *Multiplexer,
    runtime: *Runtime,

    fn init() !Real {
        return init_filtered(null);
    }

    fn init_filtered(peer_filter: ?PeerFilter) !Real {
        const mux = try std.testing.allocator.create(Multiplexer);
        errdefer std.testing.allocator.destroy(mux);
        in_place.assign_defaults(@TypeOf(mux.*), mux);
        const runtime = try std.testing.allocator.create(Runtime);
        errdefer std.testing.allocator.destroy(runtime);
        try runtime.init();
        errdefer runtime.deinit();
        try mux.start(runtime.io(), .{
            .address = .{ .ip4 = .loopback(0) },
            .finish_us = try now_us(runtime.io()) + 5000000,
            .peer_filter = peer_filter,
        });
        return .{ .mux = mux, .runtime = runtime };
    }

    fn deinit(self: Real) void {
        self.mux.stop(self.runtime.io()) catch {};
        self.runtime.deinit();
        std.testing.allocator.destroy(self.runtime);
        std.testing.allocator.destroy(self.mux);
    }
};

fn test_send_syn(io: Io, socket: Io.net.Socket, destination: Io.net.IpAddress, id: u16) !void {
    var bytes: [20]u8 = undefined;
    const syn = try test_packet(&bytes, .syn, id, 7, &.{});
    try socket.sendTimeout(io, &destination, syn, deadline(try now_us(io) + 500000));
}

test "uTP multiplexer: real shared port routes two clients without closing the sibling" {
    const real = try Real.init();
    defer real.deinit();
    const io = real.runtime.io();
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const first = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer first.close(io);
    const second = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer second.close(io);
    const bound = try real.mux.address(io);
    try test_send_syn(io, first, bound, 10);
    const a = try real.mux.accept(io, try now_us(io) + 500000);
    try test_send_syn(io, second, bound, 10);
    const b = try real.mux.accept(io, try now_us(io) + 500000);
    var output: [64]u8 = undefined;
    const initial = try real.mux.inspect(a, io, &output);
    try std.testing.expect(initial.address.eql(&first.address));
    var encoded: [64]u8 = undefined;
    const data = try test_packet(&encoded, .data, 11, 8, "first");
    try first.sendTimeout(io, &bound, data, deadline(try now_us(io) + 500000));
    const received = try real.mux.receive(a, io, &output, try now_us(io) + 500000);
    try std.testing.expectEqualSlices(u8, data, received);
    real.mux.release(a, io);
    try std.testing.expectError(error.StaleUtpHandle, real.mux.send(
        a,
        io,
        data,
        try now_us(io) + 500000,
    ));
    const reply = try test_packet(&encoded, .state, 10, 7, &.{});
    try real.mux.send(b, io, reply, try now_us(io) + 500000);
    const response = try second.receiveTimeout(io, &output, deadline(try now_us(io) + 500000));
    try std.testing.expect(response.from.eql(&bound));
    try std.testing.expectEqualSlices(u8, reply, response.data);
    real.mux.release(b, io);
    try real.mux.stop(io);
    try real.runtime.quiesce();
    const pool = real.runtime.pool.snapshot();
    try std.testing.expectEqual(@as(u32, 0), pool.used);
    try std.testing.expectEqual(@as(usize, 0), pool.denied);
    try std.testing.expectEqual(pool.calls, pool.releases);
}

const ReadTask = struct {
    mux: *Multiplexer,
    handle: Handle,
    bytes: [64]u8 = undefined,

    fn run(self: *ReadTask, io: Io) !void {
        _ = try self.mux.receive(self.handle, io, &self.bytes, try now_us(io) + 3000000);
    }
};

const AcceptTask = struct {
    mux: *Multiplexer,

    fn run(self: *AcceptTask, io: Io) !void {
        _ = try self.mux.accept(io, try now_us(io) + 3000000);
    }
};

fn await_acceptor(mux: *Multiplexer, io: Io) !void {
    for (0..500) |_| {
        mux.mutex.lockUncancelable(io);
        const accepting = mux.accepting;
        mux.mutex.unlock(io);
        if (accepting) return;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    return error.TestAcceptorNotStarted;
}

fn await_reader(mux: *Multiplexer, io: Io, index: u16) !void {
    for (0..500) |_| {
        mux.mutex.lockUncancelable(io);
        const reading = mux.router.entries[index].reading;
        mux.mutex.unlock(io);
        if (reading) return;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    return error.TestReaderNotStarted;
}

test "uTP multiplexer: bencoded datagrams go to the shared sink and uTP keeps routing" {
    const real = try Real.init();
    defer real.deinit();
    const io = real.runtime.io();
    const bound = try real.mux.address(io);
    try real.mux.stop(io);
    const channel = try std.testing.allocator.create(udp_share.Channel);
    defer std.testing.allocator.destroy(channel);
    in_place.assign_defaults(udp_share.Channel, channel);
    try real.mux.start(io, .{
        .address = bound,
        .finish_us = try now_us(io) + 2000000,
        .datagram_sink = channel.sink(),
    });
    channel.attach(io, try real.mux.bound_socket(io));
    _ = try channel.begin_consuming(io);
    defer channel.end_consuming(io);
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const client = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer client.close(io);
    const ping = "d1:ad2:id20:abcdefghij0123456789e1:q4:ping1:t2:aa1:y1:qe";
    try client.sendTimeout(io, &bound, ping, deadline(try now_us(io) + 500000));
    try test_send_syn(io, client, bound, 21);
    var output: [udp_share.datagram_bytes_max]u8 = undefined;
    const received = try channel.receive(io, &output, deadline(try now_us(io) + 500000));
    try std.testing.expectEqualStrings(ping, received.bytes);
    try std.testing.expectEqual(client.address.getPort(), received.source.getPort());
    const accepted = try real.mux.accept(io, try now_us(io) + 500000);
    real.mux.release(accepted, io);
    try std.testing.expectEqual(@as(u64, 1), channel.snapshot(io).delivered);
    try real.mux.stop(io);
    try std.testing.expect(real.mux.datagram_sink == null);
}

test "uTP multiplexer: stop wakes an active reader and permits exact port reuse" {
    const real = try Real.init();
    defer real.deinit();
    const io = real.runtime.io();
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const client = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer client.close(io);
    const bound = try real.mux.address(io);
    try test_send_syn(io, client, bound, 10);
    const first = try real.mux.accept(io, try now_us(io) + 500000);
    var task: ReadTask = .{ .mux = real.mux, .handle = first };
    var future = try io.concurrent(ReadTask.run, .{ &task, io });
    defer _ = future.cancel(io) catch {};
    try await_reader(real.mux, io, first.index);
    var accept_task: AcceptTask = .{ .mux = real.mux };
    var accept_future = try io.concurrent(AcceptTask.run, .{ &accept_task, io });
    defer _ = accept_future.cancel(io) catch {};
    try await_acceptor(real.mux, io);
    try std.testing.expectError(error.UtpMuxBusy, real.mux.accept(io, try now_us(io) + 500000));
    try std.testing.expectError(error.UtpMuxBusy, real.mux.receive(
        first,
        io,
        &task.bytes,
        try now_us(io) + 500000,
    ));
    try real.mux.stop(io);
    real.mux.mutex.lockUncancelable(io);
    const borrowers = real.mux.accepting or real.mux.read_count != 0;
    real.mux.mutex.unlock(io);
    try std.testing.expect(!borrowers);
    try std.testing.expectError(error.EndOfStream, future.await(io));
    try std.testing.expectError(error.EndOfStream, accept_future.await(io));
    try real.mux.start(io, .{ .address = bound, .finish_us = try now_us(io) + 1000000 });
    try test_send_syn(io, client, bound, 10);
    const second = try real.mux.accept(io, try now_us(io) + 500000);
    try std.testing.expect(second.generation != first.generation);
    var bytes: [20]u8 = undefined;
    const reply = try test_packet(&bytes, .state, 10, 7, &.{});
    try std.testing.expectError(error.StaleUtpHandle, real.mux.send(
        first,
        io,
        reply,
        try now_us(io) + 500000,
    ));
    real.mux.release(first, io);
    _ = try real.mux.inspect(second, io, &task.bytes);
    real.mux.release(second, io);
    try real.mux.stop(io);
    try std.testing.expectError(error.EndOfStream, real.mux.send(
        second,
        io,
        reply,
        try now_us(io) + 500000,
    ));
}

const StopTask = struct {
    mux: *Multiplexer,
    done: std.atomic.Value(bool) = .init(false),
    failure: ?anyerror = null,

    fn run(self: *StopTask, io: Io) void {
        self.mux.stop(io) catch |err| {
            self.failure = err;
        };
        self.done.store(true, .release);
    }
};

fn await_stopping(mux: *Multiplexer, io: Io) !void {
    for (0..500) |_| {
        if (mux.stop_requested.load(.acquire)) return;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    return error.TestStopNotStarted;
}

test "uTP multiplexer: closing waits for in flight send references without holding mutex" {
    const real = try Real.init();
    defer real.deinit();
    const io = real.runtime.io();
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const client = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer client.close(io);
    const bound = try real.mux.address(io);
    try test_send_syn(io, client, bound, 10);
    const handle = try real.mux.accept(io, try now_us(io) + 500000);
    const outgoing = (try real.mux.begin_transmit(handle, io, .{
        .bytes = &.{},
        .finish_us = try now_us(io) + 500000,
    })).outgoing;
    var held = true;
    errdefer if (held) real.mux.finish_transmit(handle, io, false, {}) catch {};
    var stopping: StopTask = .{ .mux = real.mux };
    var future = try io.concurrent(StopTask.run, .{ &stopping, io });
    defer {
        if (held) {
            real.mux.finish_transmit(handle, io, false, {}) catch {};
            held = false;
        }
        future.await(io);
    }
    try await_stopping(real.mux, io);
    try io.sleep(.fromMilliseconds(10), .awake);
    try std.testing.expect(!stopping.done.load(.acquire));
    var bytes: [20]u8 = undefined;
    const reply = try test_packet(&bytes, .state, 10, 7, &.{});
    try outgoing.socket.sendTimeout(io, &outgoing.address, reply, deadline(outgoing.finish_us));
    var received: [20]u8 = undefined;
    const response = try client.receiveTimeout(io, &received, deadline(try now_us(io) + 500000));
    try std.testing.expectEqualSlices(u8, reply, response.data);
    try std.testing.expectError(
        error.EndOfStream,
        real.mux.finish_transmit(handle, io, false, {}),
    );
    held = false;
    future.await(io);
    try std.testing.expect(stopping.done.load(.acquire));
    try std.testing.expectEqual(@as(?anyerror, null), stopping.failure);
}

test "uTP multiplexer: natural deadline reports timeout and stop remains successful" {
    const real = try Real.init();
    defer real.deinit();
    const io = real.runtime.io();
    try real.mux.stop(io);
    try real.mux.start(io, .{
        .address = .{ .ip4 = .loopback(0) },
        .finish_us = try now_us(io) + 50000,
    });
    try std.testing.expectError(error.Timeout, real.mux.accept(io, try now_us(io) + 500000));
    try real.mux.stop(io);
}

const capacity_pressure: Capacity = .{
    .endpoints = 8,
    .pending = 4,
    .tombstones = 4,
    .datagrams = queue_packets_max,
};
const PressureRouter = TestRouterType(capacity_pressure);
const FuzzRouters = struct { embedded: *TestRouter, pressure: *PressureRouter };
const FuzzTokens = [4]?Token;

test "uTP multiplexer: bounded route mutation preserves isolation capacities and stale tags fuzz" {
    const embedded = try TestRouter.create();
    defer embedded.destroy();
    const pressure = try PressureRouter.create();
    defer pressure.destroy();
    const context: FuzzRouters = .{ .embedded = embedded, .pressure = pressure };
    try std.testing.fuzz(context, fuzz_router, .{});
}

fn fuzz_router(context: FuzzRouters, smith: *std.testing.Smith) !void {
    const router = if (smith.value(bool)) &context.embedded.router else &context.pressure.router;
    router.clear();
    router.generation = 0;
    router.last_now_us = 0;
    router.counters = .{};
    var tokens: FuzzTokens = @splat(null);
    var time_us: u64 = 0;
    var bytes: [64]u8 = undefined;
    for (0..96) |_| {
        time_us += smith.index(100000);
        switch (smith.index(11)) {
            0, 1 => try fuzz_ingest(router, smith, time_us, &bytes),
            2 => if (router.accept()) |token| {
                tokens[smith.index(tokens.len)] = token;
            },
            3 => if (tokens[smith.index(tokens.len)]) |token| {
                _ = router.release(token);
            },
            4 => try fuzz_dequeue(router, smith, time_us),
            5 => if (smith.index(4) == 0) router.clear(),
            6, 7 => try fuzz_retire(router, smith, &tokens, time_us),
            8 => try fuzz_fin(router, smith, time_us, &bytes),
            else => try fuzz_outgoing(router, smith, &tokens, time_us),
        }
        try fuzz_invariants(router);
    }
}

fn fuzz_dequeue(router: *Router, smith: *std.testing.Smith, time_us: u64) !void {
    try router.advance(time_us);
    var output: [packet.packet_bytes_max]u8 = undefined;
    for (router.entries[0..router.entries_fresh]) |*entry| {
        if (entry.count != 0 and smith.value(bool)) {
            const received = try router.dequeue(entry, &output);
            try std.testing.expect(received.len >= packet.header_bytes);
        }
    }
}

fn fuzz_outgoing(
    router: *Router,
    smith: *std.testing.Smith,
    tokens: *FuzzTokens,
    time_us: u64,
) !void {
    const before = router.snapshot();
    const ids = [_]u16{ 0, 1, 65535, 100, 101, 102 };
    const token = router.reserve_outgoing(.{
        .address = fuzz_peer_address(smith),
        .connection_id = ids[smith.index(ids.len)],
        .finish_us = time_us + 1 + smith.index(1000000),
    }, time_us) catch |err| {
        const after = router.snapshot();
        try std.testing.expectEqual(before.active, after.active);
        try std.testing.expectEqual(before.outgoing, after.outgoing);
        if (err == error.UtpMuxFull)
            try std.testing.expectEqual(after.endpoints_capacity, after.active);
        return;
    };
    const entry = try router.checked(token);
    try std.testing.expectEqual(Direction.outgoing, entry.direction);
    try std.testing.expectEqual(@as(u8, 0), entry.count);
    tokens[smith.index(tokens.len)] = token;
}

fn fuzz_invariants(router: *const Router) !void {
    const snapshot = router.snapshot();
    try std.testing.expect(snapshot.active <= router.entries.len);
    try std.testing.expect(snapshot.pending <= router.pending.len);
    try std.testing.expect(snapshot.queued <= router.datagrams.len);
    try std.testing.expect(snapshot.tombstones <= router.tombstones.len);
    try fuzz_entry_invariants(router);
    for (router.tombstones, 0..) |record, index| {
        try std.testing.expect(record.replies <= tombstone_replies_max);
        if (!record.active) continue;
        for (router.entries[0..router.entries_fresh]) |*entry| {
            if (entry.state != .free and record.address.eql(&entry.address))
                try std.testing.expect(!ids_overlap(record.syn_id, entry.syn_id));
        }
        for (router.tombstones[index + 1 ..]) |other| {
            if (other.active and record.address.eql(&other.address))
                try std.testing.expect(!ids_overlap(record.syn_id, other.syn_id));
        }
    }
    try fuzz_pending_invariants(router);
}

fn fuzz_entry_invariants(router: *const Router) !void {
    var queued: usize = 0;
    var active: usize = 0;
    const fresh = router.entries[0..router.entries_fresh];
    for (fresh, 0..) |*entry, index| {
        try std.testing.expect(entry.count <= router.queue_limit());
        queued += entry.count;
        if (entry.state == .free) {
            try std.testing.expectEqual(@as(u8, 0), entry.count);
            continue;
        }
        active += 1;
        const receive = receive_id(entry.syn_id, entry.direction);
        const found = router.find(entry.address, receive);
        try std.testing.expectEqual(@as(?u16, @intCast(index)), found);
        for (fresh[index + 1 ..]) |*other| {
            if (other.state != .free and entry.address.eql(&other.address))
                try std.testing.expect(!ids_overlap(entry.syn_id, other.syn_id));
        }
    }
    try std.testing.expectEqual(router.datagrams.len - router.datagrams_free_len, queued);
    try std.testing.expectEqual(router.entries_fresh - router.endpoints_free_len, active);
    var indexed: usize = 0;
    for (router.lookup) |index| indexed += @intFromBool(index != index_none);
    try std.testing.expectEqual(active, indexed);
    for (router.endpoints_free[0..router.endpoints_free_len]) |index| {
        try std.testing.expect(router.entries[index].state == .free);
    }
}

fn fuzz_pending_invariants(router: *const Router) !void {
    for (router.pending, 0..) |*pending, index| {
        if (!pending.active) continue;
        try std.testing.expect(pending.generation != 0);
        for (router.entries[0..router.entries_fresh]) |*entry| {
            if (entry.state != .free and pending.address.eql(&entry.address))
                try std.testing.expect(!ids_overlap(pending.syn_id, entry.syn_id));
        }
        for (router.tombstones) |entry| {
            if (entry.active and pending.address.eql(&entry.address))
                try std.testing.expect(!ids_overlap(pending.syn_id, entry.syn_id));
        }
        var same_source: usize = 1;
        for (router.pending[index + 1 ..]) |*entry| {
            if (!entry.active or !pending.address.eql(&entry.address)) continue;
            try std.testing.expect(!ids_overlap(pending.syn_id, entry.syn_id));
            same_source += 1;
        }
        try std.testing.expect(same_source <= pending_per_source_max);
    }
}

fn fuzz_retire(
    router: *Router,
    smith: *std.testing.Smith,
    tokens: *FuzzTokens,
    time_us: u64,
) !void {
    try router.advance(time_us);
    var selected = tokens[smith.index(tokens.len)];
    if (selected == null) selected = router.accept();
    if (selected == null or smith.value(bool)) {
        for (router.entries, 0..) |*entry, index| {
            if (entry.state == .free) continue;
            selected = Token{ .index = @intCast(index), .generation = entry.generation };
            break;
        }
    }
    var token = selected orelse return;
    tokens[smith.index(tokens.len)] = token;
    if (smith.value(bool)) token.generation +%= 1;
    const entry = router.checked(token) catch null;
    var bytes: [20]u8 = undefined;
    const ack = try packet.encode(.{
        .kind = .state,
        .connection_id = if (entry) |value| send_id(value.syn_id, value.direction) else 0,
        .seq_nr = 19,
        .ack_nr = 42,
        .timestamp_us = 0,
        .timestamp_difference_us = 0,
        .window_size = 0,
    }, &bytes);
    const options: Retire = .{
        .fin_sequence = 42,
        .ack = ack,
        .finish_us = time_us + 1000 + smith.index(1500000),
    };
    if (entry == null) {
        try std.testing.expectError(error.StaleUtpHandle, router.retire(token, options));
    } else if (try router.retire(token, options)) {
        try std.testing.expectError(error.StaleUtpHandle, router.checked(token));
    } else _ = try router.checked(token);
}

fn fuzz_fin(router: *Router, smith: *std.testing.Smith, time_us: u64, bytes: []u8) !void {
    try router.advance(time_us);
    const record = router.tombstones[smith.index(router.tombstones.len)];
    if (!record.active) return;
    var address = record.address;
    var id = receive_id(record.syn_id, record.direction);
    var sequence = record.fin_sequence;
    switch (smith.index(8)) {
        2 => id +%= 1,
        3 => sequence +%= 1,
        else => |mutation| fuzz_address(&address, mutation),
    }
    const encoded = try test_packet(bytes, .fin, id, sequence, &.{});
    const route = try router.ingest(.{
        .address = address,
        .bytes = encoded,
        .now_us = time_us,
    });
    if (route == .reply) {
        const matched = router.tombstones[route.reply];
        try std.testing.expect(address.eql(&matched.address));
        try std.testing.expectEqual(receive_id(matched.syn_id, matched.direction), id);
        try std.testing.expectEqual(matched.fin_sequence, sequence);
    }
    try std.testing.expect(try router.ingest(.{
        .address = address,
        .bytes = encoded,
        .now_us = time_us,
    }) != .reply);
}

fn fuzz_address(address: *Io.net.IpAddress, mutation: usize) void {
    switch (mutation) {
        0 => {
            if (address.* == .ip4) {
                address.ip4.port +%= 1;
            } else address.ip6.port +%= 1;
        },
        1 => {
            if (address.* == .ip4) {
                address.ip4.bytes[3] +%= 1;
            } else address.ip6.bytes[15] +%= 1;
        },
        4 => {
            if (address.* == .ip6) {
                address.ip6.interface.index = 1;
            } else address.ip4.bytes[0] = 0;
        },
        5 => {
            if (address.* == .ip6) {
                address.ip6.bytes[0] = 0xff;
            } else address.ip4.bytes[0] = 224;
        },
        6 => {
            if (address.* == .ip6) {
                address.ip6.bytes = @splat(0);
                address.ip6.bytes[10] = 0xff;
                address.ip6.bytes[11] = 0xff;
                address.ip6.bytes[15] = 1;
            } else address.ip4.bytes = @splat(255);
        },
        else => {},
    }
}

fn fuzz_ingest(router: *Router, smith: *std.testing.Smith, time_us: u64, bytes: []u8) !void {
    const address = fuzz_peer_address(smith);
    const ids = [_]u16{ 0, 1, 65535, 100, 101 };
    const kind = smith.value(packet.Kind);
    const encoded = try test_packet(
        bytes,
        kind,
        ids[smith.index(ids.len)],
        @intCast(smith.index(4)),
        if (kind == .data) &.{1} else &.{},
    );
    var length = encoded.len;
    if (smith.value(bool)) length = smith.index(length + 1);
    if (length != 0 and smith.value(bool)) bytes[smith.index(length)] = smith.value(u8);
    _ = try router.ingest(.{ .address = address, .bytes = bytes[0..length], .now_us = time_us });
}

fn fuzz_peer_address(smith: *std.testing.Smith) Io.net.IpAddress {
    var address: Io.net.IpAddress = if (smith.value(bool)) .{
        .ip4 = .{
            .bytes = .{ 127, 0, 0, @intCast(smith.index(3)) },
            .port = @intCast(1000 + smith.index(3)),
        },
    } else .{ .ip6 = .{
        .bytes = .{ 0xfd, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, @intCast(smith.index(3)) },
        .port = @intCast(1000 + smith.index(3)),
    } };
    if (address == .ip6) switch (smith.index(6)) {
        0 => address.ip6.bytes[0] = 0xff,
        1 => {
            address.ip6.bytes = @splat(0);
            address.ip6.bytes[10] = 0xff;
            address.ip6.bytes[11] = 0xff;
            address.ip6.bytes[15] = 1;
        },
        2 => {
            address.ip6.bytes[0] = 0xfe;
            address.ip6.bytes[1] = 0x80;
        },
        3 => address.ip6.interface.index = 1,
        4 => address.ip6.bytes = @splat(0),
        else => {},
    };
    return address;
}

fn test_retire(router: *Router, token: Token, finish_us: u64) !bool {
    const entry = try router.checked(token);
    var bytes: [20]u8 = undefined;
    const ack = try packet.encode(.{
        .kind = .state,
        .connection_id = entry.syn_id,
        .seq_nr = 19,
        .ack_nr = 42,
        .timestamp_us = 0,
        .timestamp_difference_us = 0,
        .window_size = 0,
    }, &bytes);
    return router.retire(token, .{ .fin_sequence = 42, .ack = ack, .finish_us = finish_us });
}

test "uTP multiplexer: tombstones authenticate FIN and reserve IDs until expiry" {
    const fixture = try TestRouter.create();
    defer fixture.destroy();
    const router = &fixture.router;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(1000) };
    const token = try test_add(router, address, 65535, 1);
    try std.testing.expect(try test_retire(router, token, 100000));
    try std.testing.expectError(error.StaleUtpHandle, router.checked(token));
    try std.testing.expectEqual(@as(u16, 0), router.snapshot().active);
    var bytes: [20]u8 = undefined;
    for ([_]u16{ 65534, 65535, 0 }) |id| {
        try std.testing.expect(try router.ingest(.{
            .address = address,
            .bytes = try test_packet(&bytes, .syn, id, 11, &.{}),
            .now_us = 2,
        }) == .dropped);
    }
    const foreign: Io.net.IpAddress = .{ .ip4 = .loopback(1001) };
    try std.testing.expect(try router.ingest(.{
        .address = foreign,
        .bytes = try test_packet(&bytes, .fin, 0, 42, &.{}),
        .now_us = 3,
    }) == .dropped);
    for ([_]u16{ 41, 43 }) |sequence| {
        try std.testing.expect(try router.ingest(.{
            .address = address,
            .bytes = try test_packet(&bytes, .fin, 0, sequence, &.{}),
            .now_us = 4,
        }) == .dropped);
    }
    try std.testing.expect(try router.ingest(.{
        .address = address,
        .bytes = try test_packet(&bytes, .fin, 0, 42, &.{}),
        .now_us = 5,
    }) == .reply);
    try router.advance(100000);
    try std.testing.expectEqual(@as(u16, 0), router.snapshot().tombstones);
    _ = try test_add(router, address, 65535, 100001);
}

test "uTP multiplexer: tombstone pool never evicts and replies are bounded" {
    const fixture = try TestRouter.create();
    defer fixture.destroy();
    const router = &fixture.router;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(1000) };
    const first = try test_add(router, address, 10, 1);
    try std.testing.expect(try test_retire(router, first, 1000000));
    const second = try test_add(router, address, 20, 2);
    try std.testing.expect(try test_retire(router, second, 1000000));
    const third = try test_add(router, address, 30, 3);
    try std.testing.expect(!try test_retire(router, third, 1000000));
    _ = try router.checked(third);
    var bytes: [20]u8 = undefined;
    const fin = try test_packet(&bytes, .fin, 11, 42, &.{});
    for (0..tombstone_replies_max) |index| {
        const time_us = 1000 + index * 1000;
        try std.testing.expect(try router.ingest(.{
            .address = address,
            .bytes = fin,
            .now_us = time_us,
        }) == .reply);
        try std.testing.expect(try router.ingest(.{
            .address = address,
            .bytes = fin,
            .now_us = time_us,
        }) == .dropped);
    }
    try std.testing.expect(try router.ingest(.{
        .address = address,
        .bytes = fin,
        .now_us = 100000,
    }) == .dropped);
    try std.testing.expectEqual(@as(u64, 64), router.snapshot().tombstone_replies);
    router.clear();
    try std.testing.expectEqual(@as(u16, 0), router.snapshot().tombstones);
}

test "uTP multiplexer: retired endpoint sends final ACK and drains before port reuse" {
    const real = try Real.init();
    defer real.deinit();
    const io = real.runtime.io();
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const peer = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer peer.close(io);
    const bound = try real.mux.address(io);
    try test_send_syn(io, peer, bound, 65535);
    const handle = try real.mux.accept(io, try now_us(io) + 500000);
    var bytes: [20]u8 = undefined;
    const ack = try test_packet(&bytes, .state, 65535, 9, &.{});
    const finish_us = try now_us(io) + 50000;
    try std.testing.expect(try real.mux.retire(handle, io, .{
        .fin_sequence = 0,
        .ack = ack,
        .finish_us = finish_us,
    }));
    try std.testing.expectEqual(@as(u16, 0), real.mux.snapshot(io).active);
    try std.testing.expectError(error.StaleUtpHandle, real.mux.send(handle, io, ack, finish_us));
    const fin = try test_packet(&bytes, .fin, 0, 0, &.{});
    try peer.sendTimeout(io, &bound, fin, deadline(finish_us));
    var output: [64]u8 = undefined;
    const received = try peer.receiveTimeout(io, &output, deadline(finish_us));
    const decoded = try packet.decode(received.data);
    try std.testing.expectEqual(packet.Kind.state, decoded.kind);
    try std.testing.expectEqual(@as(u16, 65535), decoded.connection_id);
    try real.mux.drain(io);
    try std.testing.expect(try now_us(io) >= finish_us);
    try real.mux.stop(io);
    const rebound = try bound.bind(io, .{ .mode = .dgram, .protocol = .udp });
    rebound.close(io);
}

const TestDrain = struct {
    mux: *Multiplexer,
    io: Io,

    fn run(self: TestDrain) !void {
        try self.mux.drain(self.io);
    }
};

test "uTP multiplexer: stop joins a blocked tombstone drainer before closing" {
    const real = try Real.init();
    defer real.deinit();
    const io = real.runtime.io();
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const peer = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer peer.close(io);
    try test_send_syn(io, peer, try real.mux.address(io), 10);
    const handle = try real.mux.accept(io, try now_us(io) + 500000);
    var bytes: [20]u8 = undefined;
    try std.testing.expect(try real.mux.retire(handle, io, .{
        .fin_sequence = 0,
        .ack = try test_packet(&bytes, .state, 10, 9, &.{}),
        .finish_us = try now_us(io) + 1000000,
    }));
    var future = try io.concurrent(TestDrain.run, .{TestDrain{ .mux = real.mux, .io = io }});
    defer _ = future.cancel(io) catch {};
    const finish_us = try now_us(io) + 500000;
    while (true) {
        real.mux.mutex.lockUncancelable(io);
        const waiting = real.mux.draining;
        real.mux.mutex.unlock(io);
        if (waiting) break;
        if (try now_us(io) >= finish_us) return error.TestDrainMissing;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    try real.mux.stop(io);
    try std.testing.expect(!real.mux.draining);
    try std.testing.expectError(error.EndOfStream, future.await(io));
}

test "uTP multiplexer: persistent lifetime outlives operation deadlines and stop releases port" {
    const real = try Real.init();
    defer real.deinit();
    const io = real.runtime.io();
    try real.mux.stop(io);
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    try std.testing.expectError(error.InvalidTimeout, real.mux.start(io, .{
        .address = local,
        .finish_us = try now_us(io) + 61000000,
    }));
    try std.testing.expectError(error.InvalidTimeout, real.mux.start(io, .{
        .address = local,
        .finish_us = try now_us(io) - 1,
    }));
    try real.mux.start(io, .{ .address = local });
    const bound = try real.mux.address(io);
    try std.testing.expect(real.mux.finish_us == null);
    try std.testing.expectError(error.Timeout, real.mux.accept(io, try now_us(io) + 5000));
    try io.sleep(.fromMilliseconds(30), .awake);
    const peer = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer peer.close(io);
    try test_send_syn(io, peer, bound, 10);
    const handle = try real.mux.accept(io, try now_us(io) + 100000);
    var bytes: [20]u8 = undefined;
    try real.mux.send(
        handle,
        io,
        try test_packet(&bytes, .state, 10, 9, &.{}),
        try now_us(io) + 100000,
    );
    var output: [64]u8 = undefined;
    _ = try peer.receiveTimeout(io, &output, deadline(try now_us(io) + 100000));
    try std.testing.expectError(error.Timeout, real.mux.receive(
        handle,
        io,
        &output,
        try now_us(io) + 5000,
    ));
    const started_us = try now_us(io);
    try real.mux.stop(io);
    try std.testing.expect(try now_us(io) - started_us < 250000);
    const rebound = try bound.bind(io, .{ .mode = .dgram, .protocol = .udp });
    rebound.close(io);
}

fn test_queue_syn(router: *Router, address: Io.net.IpAddress, id: u16, time_us: u64) !Route {
    var bytes: [20]u8 = undefined;
    return router.ingest(.{
        .address = address,
        .bytes = try test_packet(&bytes, .syn, id, 7, &.{}),
        .now_us = time_us,
    });
}

test "uTP multiplexer: bounded SYN admission survives busy endpoints without overwriting FIFO" {
    const fixture = try TestRouter.create();
    defer fixture.destroy();
    const router = &fixture.router;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(1000) };
    const a = try test_add(router, address, 10, 1);
    const b = try test_add(router, address, 20, 2);
    for (2..capacity_embedded.endpoints) |index| {
        _ = try test_add(router, address, @intCast(index * 100), 2);
    }
    try std.testing.expect(try test_queue_syn(router, address, 30, 3) == .created);
    const first_generation = router.generation;
    try std.testing.expect(try test_queue_syn(router, address, 40, 4) == .created);
    try std.testing.expect(try test_queue_syn(router, address, 30, 5) == .dropped);
    try std.testing.expect(try test_queue_syn(router, address, 31, 6) == .dropped);
    try std.testing.expect(try test_queue_syn(router, address, 50, 7) == .dropped);
    const mutated: Io.net.IpAddress = .{ .ip4 = .{
        .bytes = .{ 127, 0, 0, 2 },
        .port = 1000,
    } };
    try std.testing.expect(try test_queue_syn(router, mutated, 30, 8) == .dropped);
    try std.testing.expectEqual(@as(u16, capacity_embedded.endpoints), router.snapshot().active);
    try std.testing.expectEqual(@as(u16, 2), router.snapshot().pending);
    try std.testing.expectEqual(@as(u64, 2), router.snapshot().full);
    try std.testing.expect(router.accept() == null);
    try std.testing.expect(router.release(b));
    const c = router.accept() orelse return error.TestAcceptMissing;
    try std.testing.expectEqual(first_generation, c.generation);
    try std.testing.expectEqual(@as(u16, 30), (try router.checked(c)).syn_id);
    try std.testing.expectError(error.StaleUtpHandle, router.checked(b));
    try std.testing.expect(!router.release(b));
    try std.testing.expect(router.release(a));
    const d = router.accept() orelse return error.TestAcceptMissing;
    try std.testing.expectEqual(first_generation + 1, d.generation);
    try std.testing.expectEqual(@as(u16, 40), (try router.checked(d)).syn_id);
    try std.testing.expectEqual(@as(u16, 0), router.snapshot().pending);
    try fuzz_invariants(router);
}

test "uTP multiplexer: queued SYN duplicates preserve original expiry and address identity" {
    const fixture = try TestRouter.create();
    defer fixture.destroy();
    const router = &fixture.router;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(1000) };
    const other: Io.net.IpAddress = .{ .ip4 = .loopback(1001) };
    try std.testing.expect(try test_queue_syn(router, address, 65535, 1) == .created);
    const generation = router.generation;
    try std.testing.expect(try test_queue_syn(router, other, 65535, 2) == .created);
    const duplicate = try test_queue_syn(router, address, 65535, pending_timeout_us);
    try std.testing.expect(duplicate == .dropped);
    try std.testing.expectEqual(generation + 1, router.generation);
    try router.advance(1 + pending_timeout_us);
    try std.testing.expectEqual(@as(u16, 1), router.snapshot().pending);
    const token = router.accept() orelse return error.TestAcceptMissing;
    try std.testing.expect((try router.checked(token)).address.eql(&other));
    try std.testing.expectEqual(generation + 1, token.generation);
    try std.testing.expectEqual(@as(u64, 1), router.snapshot().expired);
    try std.testing.expect(router.accept() == null);
    try fuzz_invariants(router);
}

const PendingAccept = struct {
    fn run(multiplexer: *Multiplexer, io: Io) !Handle {
        return multiplexer.accept(io, try now_us(io) + 500000);
    }
};

fn real_pending_accept(retire: bool) !void {
    const real = try Real.init();
    defer real.deinit();
    const io = real.runtime.io();
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var sockets: [capacity_embedded.endpoints + 1]Io.net.Socket = undefined;
    var count: usize = 0;
    defer for (sockets[0..count]) |socket| socket.close(io);
    for (&sockets) |*socket| {
        socket.* = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
        count += 1;
    }
    const bound = try real.mux.address(io);
    var handles: [capacity_embedded.endpoints]Handle = undefined;
    for (&handles, sockets[0..capacity_embedded.endpoints]) |*handle, socket| {
        try test_send_syn(io, socket, bound, 10);
        handle.* = try real.mux.accept(io, try now_us(io) + 500000);
    }
    const a = handles[0];
    const last = sockets[capacity_embedded.endpoints];
    try test_send_syn(io, last, bound, 10);
    var future = try io.concurrent(PendingAccept.run, .{ real.mux, io });
    defer _ = future.cancel(io) catch {};
    try await_acceptor(real.mux, io);
    const finish_us = try now_us(io) + 250000;
    while (real.mux.snapshot(io).pending == 0) {
        if (try now_us(io) >= finish_us) return error.TestPendingMissing;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    try io.sleep(.fromMilliseconds(20), .awake);
    var bytes: [64]u8 = undefined;
    if (retire) {
        try std.testing.expect(try real.mux.retire(a, io, .{
            .fin_sequence = 0,
            .ack = try test_packet(&bytes, .state, 10, 9, &.{}),
            .finish_us = try now_us(io) + 500000,
        }));
    } else real.mux.release(a, io);
    const c = try future.await(io);
    const initial = try real.mux.inspect(c, io, &bytes);
    try std.testing.expect(initial.address.eql(&last.address));
    try std.testing.expectEqual(@as(u16, 7), (try packet.decode(initial.data)).seq_nr);
    try std.testing.expect(try now_us(io) < finish_us);
    const state = try test_packet(&bytes, .state, 10, 9, &.{});
    try real.mux.send(c, io, state, try now_us(io) + 250000);
    var output: [64]u8 = undefined;
    const received = try last.receiveTimeout(io, &output, deadline(finish_us));
    try std.testing.expectEqual(packet.Kind.state, (try packet.decode(received.data)).kind);
    const received_count = real.mux.snapshot(io).received;
    try std.testing.expectEqual(@as(u64, capacity_embedded.endpoints + 1), received_count);
    for (handles[1..]) |handle| real.mux.release(handle, io);
    real.mux.release(c, io);
}

test "uTP multiplexer: release and retirement admit retained SYN without retransmission" {
    try real_pending_accept(false);
    try real_pending_accept(true);
}

test "uTP multiplexer: IPv6 equal IDs on distinct addresses never cross queue boundaries" {
    const fixture = try TestRouter.create();
    defer fixture.destroy();
    const router = &fixture.router;
    const first = try Io.net.IpAddress.parseLiteral("[fd12::1]:1000");
    const second = try Io.net.IpAddress.parseLiteral("[fd12::2]:1000");
    const a = try test_add(router, first, 65535, 1);
    const b = try test_add(router, second, 65535, 2);
    var bytes: [64]u8 = undefined;
    const data = try test_packet(&bytes, .data, 0, 8, "first");
    try std.testing.expectEqual(a.index, (try router.ingest(.{
        .address = first,
        .bytes = data,
        .now_us = 3,
    })).queued);
    try std.testing.expectEqual(b.index, (try router.ingest(.{
        .address = second,
        .bytes = data,
        .now_us = 4,
    })).queued);
    var scoped = first;
    scoped.ip6.interface.index = 1;
    try std.testing.expect(try router.ingest(.{
        .address = scoped,
        .bytes = data,
        .now_us = 5,
    }) == .dropped);
    try std.testing.expectEqual(@as(u8, 1), (try router.checked(a)).count);
    try std.testing.expectEqual(@as(u8, 1), (try router.checked(b)).count);
    try fuzz_invariants(router);
}

fn ipv6_retirement(
    real: Real,
    peer: Io.net.Socket,
    bound: Io.net.IpAddress,
    handle: Handle,
) !void {
    const io = real.runtime.io();
    var bytes: [20]u8 = undefined;
    const fin = try test_packet(&bytes, .fin, 0, 42, &.{});
    try peer.sendTimeout(io, &bound, fin, deadline(try now_us(io) + 500000));
    var output: [64]u8 = undefined;
    const incoming = try real.mux.receive(handle, io, &output, try now_us(io) + 500000);
    try std.testing.expectEqual(packet.Kind.fin, (try packet.decode(incoming)).kind);
    var ack_bytes: [20]u8 = undefined;
    const ack = try packet.encode(.{
        .kind = .state,
        .connection_id = 65535,
        .seq_nr = 9,
        .ack_nr = 42,
        .timestamp_us = 0,
        .timestamp_difference_us = 0,
        .window_size = 0,
    }, &ack_bytes);
    try std.testing.expect(try real.mux.retire(handle, io, .{
        .fin_sequence = 42,
        .ack = ack,
        .finish_us = try now_us(io) + 500000,
    }));
    try peer.sendTimeout(io, &bound, fin, deadline(try now_us(io) + 500000));
    const reply = try peer.receiveTimeout(io, &output, deadline(try now_us(io) + 500000));
    try std.testing.expectEqual(@as(u16, 42), (try packet.decode(reply.data)).ack_nr);
}

test "uTP multiplexer: real IPv6 peers share one port retain FIN recovery and close cleanly" {
    const real = try Real.init();
    defer real.deinit();
    const io = real.runtime.io();
    try real.mux.stop(io);
    const local: Io.net.IpAddress = .{ .ip6 = .loopback(0) };
    try real.mux.start(io, .{ .address = local });
    const bound = try real.mux.address(io);
    const first = try local.bind(io, .{ .mode = .dgram, .protocol = .udp, .ip6_only = true });
    defer first.close(io);
    const second = try local.bind(io, .{ .mode = .dgram, .protocol = .udp, .ip6_only = true });
    defer second.close(io);
    var foreign_bytes: [20]u8 = undefined;
    const foreign = try test_packet(&foreign_bytes, .syn, 65535, 7, &.{});
    try real.mux.dispatch(io, real.mux.socket.?, .{ .ip4 = .loopback(1000) }, foreign, false);
    try std.testing.expectEqual(@as(u16, 0), real.mux.snapshot(io).pending);
    try std.testing.expectEqual(@as(u64, 1), real.mux.snapshot(io).malformed);
    try test_send_syn(io, first, bound, 65535);
    const a = try real.mux.accept(io, try now_us(io) + 500000);
    try test_send_syn(io, second, bound, 65535);
    const b = try real.mux.accept(io, try now_us(io) + 500000);
    var bytes: [64]u8 = undefined;
    const data = try test_packet(&bytes, .data, 0, 8, "ipv6");
    try second.sendTimeout(io, &bound, data, deadline(try now_us(io) + 500000));
    var output: [64]u8 = undefined;
    const received = try real.mux.receive(b, io, &output, try now_us(io) + 500000);
    try std.testing.expectEqualSlices(u8, data, received);
    try std.testing.expectError(error.Timeout, real.mux.receive(
        a,
        io,
        &output,
        try now_us(io) + 5000,
    ));
    try ipv6_retirement(real, second, bound, b);
    try first.sendTimeout(io, &bound, data, deadline(try now_us(io) + 500000));
    _ = try real.mux.receive(a, io, &output, try now_us(io) + 500000);
    try std.testing.expectEqual(@as(u16, 1), real.mux.snapshot(io).active);
    try real.mux.stop(io);
    const rebound = try bound.bind(io, .{
        .mode = .dgram,
        .protocol = .udp,
        .ip6_only = true,
    });
    rebound.close(io);
}

test "uTP multiplexer: IPv4 and IPv6 peers with equal IDs stay in separate address spaces" {
    const fixture = try TestRouter.create();
    defer fixture.destroy();
    const router = &fixture.router;
    const ipv4: Io.net.IpAddress = .{ .ip4 = .loopback(1000) };
    const ipv6: Io.net.IpAddress = .{ .ip6 = .loopback(1000) };
    const a = try test_add(router, ipv4, 65535, 1);
    const b = try test_add(router, ipv6, 65535, 2);
    var bytes: [64]u8 = undefined;
    const data = try test_packet(&bytes, .data, 0, 8, "isolated");
    try std.testing.expectEqual(a.index, (try router.ingest(.{
        .address = ipv4,
        .bytes = data,
        .now_us = 3,
    })).queued);
    try std.testing.expectEqual(@as(u8, 0), (try router.checked(b)).count);
    try std.testing.expectEqual(b.index, (try router.ingest(.{
        .address = ipv6,
        .bytes = data,
        .now_us = 4,
    })).queued);
    try std.testing.expectEqual(@as(u8, 1), (try router.checked(a)).count);
}

test "uTP multiplexer: shared transmit gate preserves send deadlines and recovery" {
    const real = try Real.init();
    defer real.deinit();
    const io = real.runtime.io();
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const peer = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer peer.close(io);
    try test_send_syn(io, peer, try real.mux.address(io), 12);
    const handle = try real.mux.accept(io, try now_us(io) + 500000);
    var initial: [20]u8 = undefined;
    const enabled = (try real.mux.inspect(handle, io, &initial)).path_mtu_enabled;
    _ = try real.mux.acquire_transmit(io, .{
        .finish_us = try now_us(io) + 500000,
        .probe = true,
    });
    var held = true;
    defer if (held) real.mux.release_transmit(io, true);
    try std.testing.expectError(error.Timeout, real.mux.send(
        handle,
        io,
        "ordinary",
        try now_us(io) + 10000,
    ));
    if (enabled) try std.testing.expectError(error.Timeout, real.mux.send_probe(
        handle,
        io,
        "probe",
        try now_us(io) + 10000,
    ));
    try std.testing.expectEqual(@as(u16, 0), real.mux.send_count);
    real.mux.release_transmit(io, true);
    held = false;
    if (enabled) {
        try real.mux.send_probe(handle, io, "probe", try now_us(io) + 100000);
    } else try real.mux.send(handle, io, "probe", try now_us(io) + 100000);
    var output: [64]u8 = undefined;
    const received = try peer.receiveTimeout(io, &output, deadline(try now_us(io) + 100000));
    try std.testing.expectEqualStrings("probe", received.data);
}

const HeldSends = struct {
    peers: [4]Io.net.Socket,
    handles: [4]Handle,

    fn open(real: *const Real, io: Io) !HeldSends {
        const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        var result: HeldSends = undefined;
        for (&result.peers, &result.handles, 0..) |*peer, *handle, index| {
            peer.* = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
            errdefer peer.close(io);
            try test_send_syn(io, peer.*, try real.mux.address(io), @intCast(20 + 10 * index));
            handle.* = try real.mux.accept(io, try now_us(io) + 500000);
        }
        return result;
    }
};

test "uTP multiplexer: peers send together and a path probe waits for its turn alone" {
    const real = try Real.init();
    defer real.deinit();
    const io = real.runtime.io();
    const held = try HeldSends.open(&real, io);
    defer for (held.peers) |peer| peer.close(io);
    const soon: Multiplexer.PeerSend = .{ .bytes = &.{}, .finish_us = try now_us(io) + 5000000 };
    _ = try real.mux.begin_transmit(held.handles[0], io, soon);
    var sending = true;
    defer if (sending) real.mux.finish_transmit(held.handles[0], io, false, {}) catch {};
    try real.mux.send(held.handles[1], io, "beside", try now_us(io) + 500000);
    var output: [64]u8 = undefined;
    const beside = try held.peers[1].receiveTimeout(io, &output, deadline(soon.finish_us));
    try std.testing.expectEqualStrings("beside", beside.data);
    try std.testing.expectError(error.Timeout, real.mux.acquire_transmit(io, .{
        .finish_us = try now_us(io) + 10000,
        .probe = true,
    }));
    try std.testing.expectEqual(@as(u16, 0), real.mux.probes_waiting);
    try real.mux.send(held.handles[1], io, "after", try now_us(io) + 500000);
    const after = try held.peers[1].receiveTimeout(io, &output, deadline(soon.finish_us));
    try std.testing.expectEqualStrings("after", after.data);
    sending = false;
    try real.mux.finish_transmit(held.handles[0], io, false, {});
    _ = try real.mux.acquire_transmit(io, .{
        .finish_us = try now_us(io) + 500000,
        .probe = true,
    });
    real.mux.release_transmit(io, true);
    try std.testing.expectEqual(@as(u16, 0), real.mux.transmits);
    try std.testing.expectEqual(@as(u16, 0), real.mux.send_count);
}

fn transmit_turn(mux: *Multiplexer, io: Io, wait: Multiplexer.TransmitWait) anyerror!void {
    _ = try mux.acquire_transmit(io, wait);
    mux.release_transmit(io, wait.probe);
}

fn wait_probe(mux: *Multiplexer, io: Io) !void {
    for (0..2000) |_| {
        mux.mutex.lockUncancelable(io);
        const waiting = mux.probes_waiting;
        mux.mutex.unlock(io);
        if (waiting != 0) return;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    return error.Timeout;
}

test "uTP multiplexer: a waiting probe holds back new sends" {
    const real = try Real.init();
    defer real.deinit();
    const io = real.runtime.io();
    const held = try HeldSends.open(&real, io);
    defer for (held.peers) |peer| peer.close(io);
    const finish_us = try now_us(io) + 5000000;
    _ = try real.mux.begin_transmit(held.handles[0], io, .{
        .bytes = &.{},
        .finish_us = finish_us,
    });
    var sending = true;
    defer if (sending) real.mux.finish_transmit(held.handles[0], io, false, {}) catch {};
    var probe = try io.concurrent(transmit_turn, .{
        real.mux, io, Multiplexer.TransmitWait{ .finish_us = finish_us, .probe = true },
    });
    defer probe.cancel(io) catch {};
    try wait_probe(real.mux, io);
    try std.testing.expectError(
        error.Timeout,
        real.mux.send(held.handles[1], io, "late", try now_us(io) + 50000),
    );
    sending = false;
    try real.mux.finish_transmit(held.handles[0], io, false, {});
    try probe.await(io);
    try real.mux.send(held.handles[1], io, "after", try now_us(io) + 500000);
    var output: [64]u8 = undefined;
    const received = try held.peers[1].receiveTimeout(io, &output, deadline(finish_us));
    try std.testing.expectEqualStrings("after", received.data);
}

test "uTP multiplexer: a sleeping probe or send wakes when the port becomes free" {
    const real = try Real.init();
    defer real.deinit();
    const io = real.runtime.io();
    const finish_us = try now_us(io) + 10000000;
    for ([_]bool{ true, false }) |probe| {
        _ = try real.mux.acquire_transmit(io, .{ .finish_us = finish_us, .probe = !probe });
        var holding = true;
        defer if (holding) real.mux.release_transmit(io, !probe);
        var sleeper = try io.concurrent(transmit_turn, .{
            real.mux, io, Multiplexer.TransmitWait{ .finish_us = finish_us, .probe = probe },
        });
        defer sleeper.cancel(io) catch {};
        try io.sleep(.fromMilliseconds(20), .awake);
        holding = false;
        real.mux.release_transmit(io, !probe);
        try sleeper.await(io);
    }
    try std.testing.expectEqual(@as(u16, 0), real.mux.transmits);
    try std.testing.expect(!real.mux.probing);
}

const RepeatedSend = struct {
    real: *const Real,
    peer: Io.net.Socket,
    handle: Handle,
    mark: u8,

    fn until_canceled(self: *const RepeatedSend, io: Io) anyerror!void {
        var bytes: [1200]u8 = @splat(self.mark);
        defer std.crypto.secureZero(u8, &bytes);
        while (true)
            try self.real.mux.send(self.handle, io, &bytes, try now_us(io) + 2000000);
    }

    fn numbered(self: *const RepeatedSend, io: Io) anyerror!void {
        var bytes: [1200]u8 = @splat(self.mark);
        var output: [1500]u8 = undefined;
        for (0..100) |round| {
            std.mem.writeInt(u16, bytes[0..2], @intCast(round), .big);
            const finish_us = try now_us(io) + 2000000;
            try self.real.mux.send(self.handle, io, &bytes, finish_us);
            const received = try self.peer.receiveTimeout(io, &output, deadline(finish_us));
            try std.testing.expectEqualSlices(u8, &bytes, received.data);
        }
    }

    fn drain(self: *const RepeatedSend, io: Io) !u32 {
        const expected: [1200]u8 = @splat(self.mark);
        var output: [1500]u8 = undefined;
        var count: u32 = 0;
        while (true) {
            const received = self.peer.receiveTimeout(
                io,
                &output,
                deadline(try now_us(io) + 1000),
            ) catch |err| return if (err == error.Timeout) count else err;
            try std.testing.expectEqualSlices(u8, &expected, received.data);
            count += 1;
        }
    }
};

test "uTP multiplexer: canceling a send leaves the sends beside it whole" {
    const real = try Real.init();
    defer real.deinit();
    const io = real.runtime.io();
    const held = try HeldSends.open(&real, io);
    defer for (held.peers) |peer| peer.close(io);
    var sends: [4]RepeatedSend = undefined;
    for (&sends, held.peers, held.handles, 0..) |*repeated, peer, handle, index| {
        repeated.* = .{
            .real = &real,
            .peer = peer,
            .handle = handle,
            .mark = @intCast(index + 1),
        };
    }
    var beside: [3]Io.Future(anyerror!void) = undefined;
    var started: usize = 0;
    defer for (beside[0..started]) |*future| future.cancel(io) catch {};
    for (&beside, sends[1..]) |*future, *repeated| {
        future.* = try io.concurrent(RepeatedSend.numbered, .{ repeated, io });
        started += 1;
    }
    var received: u32 = 0;
    for (0..20) |round| {
        var canceled = try io.concurrent(RepeatedSend.until_canceled, .{ &sends[0], io });
        io.sleep(.fromMicroseconds(@intCast(round * 50)), .awake) catch {};
        try std.testing.expectError(error.Canceled, canceled.cancel(io));
        received += try sends[0].drain(io);
    }
    for (&beside) |*future| try future.await(io);
    try std.testing.expect(received != 0);
    try real.mux.send(held.handles[0], io, "again", try now_us(io) + 500000);
    try std.testing.expectEqual(@as(u16, 0), real.mux.transmits);
    try std.testing.expectEqual(@as(u16, 0), real.mux.send_count);
}

test "uTP multiplexer: tombstone replies share the same transmit gate" {
    const real = try Real.init();
    defer real.deinit();
    const io = real.runtime.io();
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const peer = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer peer.close(io);
    const bound = try real.mux.address(io);
    try test_send_syn(io, peer, bound, 65535);
    const handle = try real.mux.accept(io, try now_us(io) + 500000);
    var bytes: [20]u8 = undefined;
    const ack = try test_packet(&bytes, .state, 65535, 9, &.{});
    const finish_us = try now_us(io) + 500000;
    try std.testing.expect(try real.mux.retire(handle, io, .{
        .fin_sequence = 0,
        .ack = ack,
        .finish_us = finish_us,
    }));
    _ = try real.mux.acquire_transmit(io, .{ .finish_us = finish_us, .probe = true });
    var held = true;
    defer if (held) real.mux.release_transmit(io, true);
    const fin = try test_packet(&bytes, .fin, 0, 0, &.{});
    try peer.sendTimeout(io, &bound, fin, deadline(finish_us));
    var output: [64]u8 = undefined;
    try std.testing.expectError(error.Timeout, peer.receiveTimeout(
        io,
        &output,
        deadline(try now_us(io) + 30000),
    ));
    for (0..100) |_| {
        if (real.mux.snapshot(io).network_errors != 0) break;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    const snapshot = real.mux.snapshot(io);
    try std.testing.expectEqual(@as(u64, 1), snapshot.tombstone_replies);
    try std.testing.expect(snapshot.network_errors >= 1);
    real.mux.release_transmit(io, true);
    held = false;
    try peer.sendTimeout(io, &bound, fin, deadline(finish_us));
    const received = try peer.receiveTimeout(io, &output, deadline(finish_us));
    try std.testing.expectEqual(packet.Kind.state, (try packet.decode(received.data)).kind);
}

test "uTP multiplexer: outgoing reservation routes replies without emitting a datagram" {
    const fixture = try TestRouter.create();
    defer fixture.destroy();
    const router = &fixture.router;
    const address = try Io.net.IpAddress.parseLiteral("127.0.0.1:49001");
    const token = try router.reserve_outgoing(.{
        .address = address,
        .connection_id = 65535,
        .finish_us = 100,
    }, 1);
    const entry = try router.checked(token);
    try std.testing.expectEqual(Direction.outgoing, entry.direction);
    try std.testing.expectEqual(@as(u16, 0), entry.initial.length);
    try std.testing.expectEqual(@as(u8, 0), entry.count);
    var bytes: [20]u8 = undefined;
    const reply = try test_packet(&bytes, .state, 65535, 12, &.{});
    const route = try router.ingest(.{ .address = address, .bytes = reply, .now_us = 2 });
    try std.testing.expect(route == .queued);
    try std.testing.expectEqual(token.index, route.queued);
    try std.testing.expectEqual(@as(u8, 1), entry.count);
    try std.testing.expectEqualSlices(u8, reply, test_queued(router, entry, 0));
    const wrong = try test_packet(&bytes, .state, 0, 13, &.{});
    try std.testing.expect(try router.ingest(.{
        .address = address,
        .bytes = wrong,
        .now_us = 3,
    }) == .dropped);
    try std.testing.expectEqual(@as(u8, 1), entry.count);
    try std.testing.expectEqual(@as(u64, 1), router.snapshot().outgoing);
    try std.testing.expectEqual(@as(u64, 0), router.snapshot().created);
}

test "uTP multiplexer: outgoing IDs reject pending collisions including rollover" {
    const fixture = try TestRouter.create();
    defer fixture.destroy();
    const router = &fixture.router;
    const address = try Io.net.IpAddress.parseLiteral("127.0.0.1:49001");
    var bytes: [20]u8 = undefined;
    _ = try router.ingest(.{
        .address = address,
        .bytes = try test_packet(&bytes, .syn, 65535, 7, &.{}),
        .now_us = 1,
    });
    for ([_]u16{ 65534, 65535, 0 }) |id| {
        try std.testing.expectError(error.UtpConnectionCollision, router.reserve_outgoing(.{
            .address = address,
            .connection_id = id,
            .finish_us = 100,
        }, 2));
    }
    try std.testing.expectEqual(@as(u16, 0), router.snapshot().active);
    try std.testing.expectEqual(@as(u16, 1), router.snapshot().pending);
    const incoming = router.accept() orelse return error.TestAcceptMissing;
    try std.testing.expectEqual(Direction.incoming, (try router.checked(incoming)).direction);
    try std.testing.expectError(error.UtpConnectionCollision, router.reserve_outgoing(.{
        .address = address,
        .connection_id = 0,
        .finish_us = 100,
    }, 3));
}

test "uTP multiplexer: outgoing exhaustion cancellation and stale generation are bounded" {
    const fixture = try TestRouter.create();
    defer fixture.destroy();
    const router = &fixture.router;
    const address = try Io.net.IpAddress.parseLiteral("127.0.0.1:49001");
    var tokens: [capacity_embedded.endpoints]Token = undefined;
    for (&tokens, 0..) |*token, index| {
        token.* = try router.reserve_outgoing(.{
            .address = address,
            .connection_id = @intCast(index * 4),
            .finish_us = 100,
        }, 1);
    }
    try std.testing.expectError(error.UtpMuxFull, router.reserve_outgoing(.{
        .address = address,
        .connection_id = 100,
        .finish_us = 100,
    }, 2));
    try std.testing.expect(router.release(tokens[0]));
    const replacement = try router.reserve_outgoing(.{
        .address = address,
        .connection_id = 100,
        .finish_us = 100,
    }, 3);
    try std.testing.expectEqual(tokens[0].index, replacement.index);
    try std.testing.expect(tokens[0].generation != replacement.generation);
    try std.testing.expect(!router.release(tokens[0]));
    try std.testing.expectError(error.StaleUtpHandle, router.checked(tokens[0]));
    _ = try router.checked(replacement);
    try std.testing.expect(router.release(replacement));
    router.generation = std.math.maxInt(u32);
    try std.testing.expectError(error.GenerationExhausted, router.reserve_outgoing(.{
        .address = address,
        .connection_id = 100,
        .finish_us = 100,
    }, 4));
}

test "uTP multiplexer: expired and invalid outgoing admission creates no endpoint" {
    const fixture = try TestRouter.create();
    defer fixture.destroy();
    const router = &fixture.router;
    const address = try Io.net.IpAddress.parseLiteral("127.0.0.1:49001");
    try std.testing.expectError(error.Timeout, router.reserve_outgoing(.{
        .address = address,
        .connection_id = 9,
        .finish_us = 1,
    }, 1));
    try std.testing.expectError(error.InvalidPort, router.reserve_outgoing(.{
        .address = .{ .ip4 = .loopback(0) },
        .connection_id = 9,
        .finish_us = 100,
    }, 1));
    try std.testing.expectEqual(@as(u32, 0), router.generation);
    try std.testing.expectEqual(@as(u16, 0), router.snapshot().active);
}

test "uTP multiplexer: outgoing retirement keeps directional IDs until expiry" {
    const fixture = try TestRouter.create();
    defer fixture.destroy();
    const router = &fixture.router;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(49001) };
    const token = try router.reserve_outgoing(.{
        .address = address,
        .connection_id = 65535,
        .finish_us = 100,
    }, 1);
    var ack_bytes: [packet.header_bytes]u8 = undefined;
    const ack = try packet.encode(.{
        .kind = .state,
        .connection_id = 0,
        .seq_nr = 5,
        .ack_nr = 17,
        .timestamp_us = 0,
        .timestamp_difference_us = 0,
        .window_size = 100,
    }, &ack_bytes);
    try std.testing.expect(try router.retire(token, .{
        .fin_sequence = 17,
        .ack = ack,
        .finish_us = 10,
    }));
    try std.testing.expectError(error.StaleUtpHandle, router.checked(token));
    var fin_bytes: [packet.header_bytes]u8 = undefined;
    const route = try router.ingest(.{
        .address = address,
        .bytes = try test_packet(&fin_bytes, .fin, 65535, 17, &.{}),
        .now_us = 2,
    });
    try std.testing.expect(route == .reply);
    try std.testing.expectError(error.UtpConnectionCollision, router.reserve_outgoing(.{
        .address = address,
        .connection_id = 0,
        .finish_us = 100,
    }, 3));
    try router.advance(10);
    const incoming = try test_add(router, address, 65535, 10);
    try std.testing.expectEqual(token.index, incoming.index);
    try std.testing.expectEqual(Direction.incoming, (try router.checked(incoming)).direction);
    try std.testing.expect(!router.release(token));
}

test "uTP multiplexer: crossed SYNs keep two directional connections on each bind" {
    const first_fixture = try TestRouter.create();
    defer first_fixture.destroy();
    const second_fixture = try TestRouter.create();
    defer second_fixture.destroy();
    const routers = [_]*Router{ &first_fixture.router, &second_fixture.router };
    const addresses = [_]Io.net.IpAddress{
        .{ .ip4 = .loopback(49001) },
        .{ .ip4 = .loopback(49002) },
    };
    const ids = [_]u16{ 10, 20 };
    var outgoing: [2]Token = undefined;
    var incoming: [2]Token = undefined;
    for (routers, 0..) |router, index| {
        outgoing[index] = try router.reserve_outgoing(.{
            .address = addresses[1 - index],
            .connection_id = ids[index],
            .finish_us = 100,
        }, 1);
    }
    for (routers, 0..) |router, index| {
        incoming[index] = try test_add(router, addresses[1 - index], ids[1 - index], 2);
        try std.testing.expectEqual(@as(u16, 2), router.snapshot().active);
        try std.testing.expect(outgoing[index].index != incoming[index].index);
    }
    var bytes: [packet.header_bytes + 1]u8 = undefined;
    for (routers, 0..) |router, index| {
        const state = try test_packet(&bytes, .state, ids[index], 8, &.{});
        const established = try router.ingest(.{
            .address = addresses[1 - index],
            .bytes = state,
            .now_us = 3,
        });
        try std.testing.expect(established == .queued);
        try std.testing.expectEqual(outgoing[index].index, established.queued);
        const data = try test_packet(&bytes, .data, ids[1 - index] + 1, 8, "x");
        const delivered = try router.ingest(.{
            .address = addresses[1 - index],
            .bytes = data,
            .now_us = 4,
        });
        try std.testing.expect(delivered == .queued);
        try std.testing.expectEqual(incoming[index].index, delivered.queued);
        try std.testing.expectEqual(@as(u8, 1), (try router.checked(outgoing[index])).count);
        try std.testing.expectEqual(@as(u8, 1), (try router.checked(incoming[index])).count);
    }
}

test "uTP multiplexer: peer cancellation retains its token and isolates other generations" {
    const fixture = try TestRouter.create();
    defer fixture.destroy();
    const router = &fixture.router;
    const first: Io.net.IpAddress = .{ .ip4 = .loopback(49001) };
    const second: Io.net.IpAddress = .{ .ip4 = .loopback(49002) };
    const a = try router.reserve_outgoing(.{
        .address = first,
        .connection_id = 10,
        .finish_us = 100,
    }, 1);
    const b = try router.reserve_outgoing(.{
        .address = second,
        .connection_id = 10,
        .finish_us = 100,
    }, 1);
    var bytes: [packet.header_bytes]u8 = undefined;
    const reply = try test_packet(&bytes, .state, 10, 8, &.{});
    _ = try router.ingest(.{ .address = first, .bytes = reply, .now_us = 2 });
    _ = try router.ingest(.{ .address = second, .bytes = reply, .now_us = 2 });
    try std.testing.expect(router.cancel_peer(a, .ip_address_blocked));
    const canceled = try router.checked(a);
    try std.testing.expectEqual(@as(u16, 2), router.snapshot().active);
    try std.testing.expectEqual(@as(u8, 0), canceled.count);
    try std.testing.expectError(error.IpAddressBlocked, check_cancel_reason(
        canceled.cancel_reason,
    ));
    try std.testing.expect(!router.cancel_peer(a, .canceled));
    try std.testing.expect(try router.ingest(.{
        .address = first,
        .bytes = reply,
        .now_us = 3,
    }) == .dropped);
    try std.testing.expectEqual(@as(u8, 0), canceled.count);
    const live = try router.checked(b);
    try check_cancel_reason(live.cancel_reason);
    try std.testing.expectEqual(@as(u8, 1), live.count);
    try std.testing.expect(router.release(a));
    const replacement = try router.reserve_outgoing(.{
        .address = first,
        .connection_id = 10,
        .finish_us = 100,
    }, 4);
    try std.testing.expectEqual(a.index, replacement.index);
    try std.testing.expect(!router.cancel_peer(a, .ip_address_blocked));
    try check_cancel_reason((try router.checked(replacement)).cancel_reason);
    try std.testing.expect(router.cancel_peer(replacement, .canceled));
    try std.testing.expectError(error.UtpPeerCanceled, check_cancel_reason(
        (try router.checked(replacement)).cancel_reason,
    ));
}

test "uTP multiplexer: solicited inbound filter drops SYN until the bind sends first" {
    const Runtime = @import("../../io/runtime.zig").Runtime;
    const mux = try std.testing.allocator.create(Multiplexer);
    defer std.testing.allocator.destroy(mux);
    in_place.assign_defaults(@TypeOf(mux.*), mux);
    const runtime = try std.testing.allocator.create(Runtime);
    defer std.testing.allocator.destroy(runtime);
    try runtime.init();
    defer runtime.deinit();
    const io = runtime.io();
    try mux.start(io, .{
        .address = .{ .ip4 = .loopback(0) },
        .finish_us = try now_us(io) + 5000000,
        .inbound_filter = .solicited_only,
    });
    defer mux.stop(io) catch {};
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const peer = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer peer.close(io);
    const bound = try mux.address(io);
    try test_send_syn(io, peer, bound, 30);
    try std.testing.expectError(error.Timeout, mux.accept(io, try now_us(io) + 200000));
    try std.testing.expectEqual(@as(u64, 1), mux.snapshot(io).filtered);
    try std.testing.expectEqual(@as(u16, 0), mux.snapshot(io).pending);
    const handle = try mux.reserve_outgoing(io, .{
        .address = peer.address,
        .connection_id = 500,
        .finish_us = try now_us(io) + 1000000,
    });
    var bytes: [packet.header_bytes]u8 = undefined;
    const syn = try test_packet(&bytes, .syn, 500, 1, &.{});
    try mux.send(handle, io, syn, try now_us(io) + 500000);
    var output: [64]u8 = undefined;
    const sent = try peer.receiveTimeout(io, &output, deadline(try now_us(io) + 500000));
    try std.testing.expectEqualSlices(u8, syn, sent.data);
    try test_send_syn(io, peer, bound, 30);
    const accepted = try mux.accept(io, try now_us(io) + 500000);
    const initial = try mux.inspect(accepted, io, &output);
    try std.testing.expect(initial.address.eql(&peer.address));
    try std.testing.expectEqual(@as(u64, 1), mux.snapshot(io).filtered);
    mux.release(accepted, io);
    mux.release(handle, io);
}

fn test_relayed_syn(io: Io, relay: Io.net.Socket, mux_address: Io.net.IpAddress) !void {
    const peer: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 10, 0, 0, 7 }, .port = 6881 } };
    var bytes: [packet.header_bytes]u8 = undefined;
    const syn = try test_packet(&bytes, .syn, 41, 7, &.{});
    var wrapped: [relayed_bytes_max]u8 = undefined;
    const relay_view: Relay = .{ .address = relay.address };
    const datagram = try relay_view.wrap_address(&wrapped, peer, syn);
    try relay.sendTimeout(io, &mux_address, datagram, deadline(try now_us(io) + 500000));
}

fn test_relayed_inbound(filter: InboundFilter) !?Io.net.IpAddress {
    const Runtime = @import("../../io/runtime.zig").Runtime;
    const mux = try std.testing.allocator.create(Multiplexer);
    defer std.testing.allocator.destroy(mux);
    in_place.assign_defaults(@TypeOf(mux.*), mux);
    const runtime = try std.testing.allocator.create(Runtime);
    defer std.testing.allocator.destroy(runtime);
    try runtime.init();
    defer runtime.deinit();
    const io = runtime.io();
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const relay = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer relay.close(io);
    const socket = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    try mux.start_bound_options(io, socket, .{
        .finish_us = try now_us(io) + 5000000,
        .inbound_filter = filter,
        .relay = .{ .address = relay.address },
    });
    defer mux.stop(io) catch {};
    try test_relayed_syn(io, relay, socket.address);
    const accepted = mux.accept(io, try now_us(io) + 300000) catch |err| {
        if (err != error.Timeout) return err;
        try std.testing.expectEqual(@as(u64, 1), mux.snapshot(io).filtered);
        return null;
    };
    defer mux.release(accepted, io);
    var output: [64]u8 = undefined;
    const initial = try mux.inspect(accepted, io, &output);
    var state: [packet.header_bytes]u8 = undefined;
    const reply = try test_packet(&state, .state, 41, 1, &.{});
    try mux.send(accepted, io, reply, try now_us(io) + 500000);
    var received: [relayed_bytes_max]u8 = undefined;
    const sent = try relay.receiveTimeout(io, &received, deadline(try now_us(io) + 500000));
    const unwrapped = try (Relay{ .address = relay.address }).unwrap(relay.address, sent.data);
    try std.testing.expect(unwrapped.source.eql(&initial.address));
    try std.testing.expectEqualSlices(u8, reply, unwrapped.payload);
    mux.fail(io, error.AssociationClosed);
    try std.testing.expectError(error.AssociationClosed, mux.accept(io, try now_us(io) + 1000));
    return initial.address;
}

test "uTP multiplexer: relayed SYNs need an open inbound filter and keep the wrapped peer" {
    try std.testing.expect(try test_relayed_inbound(.solicited_only) == null);
    const peer = (try test_relayed_inbound(.open)) orelse return error.TestUnexpectedResult;
    const expected: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 10, 0, 0, 7 }, .port = 6881 } };
    try std.testing.expect(peer.eql(&expected));
}

test "uTP multiplexer: solicited destinations refresh on reuse and evict the least recent" {
    var solicited: Solicited = .{ .filter = .solicited_only };
    const first: Io.net.IpAddress = .{ .ip4 = .loopback(2000) };
    solicited.note(first);
    for (0..solicited_max - 1) |index| {
        solicited.note(.{ .ip4 = .loopback(@intCast(3000 + index)) });
    }
    solicited.note(first);
    solicited.note(.{ .ip4 = .loopback(4000) });
    try std.testing.expectEqual(@as(u8, solicited_max), solicited.len);
    try std.testing.expect(solicited.permits(first));
    try std.testing.expect(solicited.permits(.{ .ip4 = .loopback(4000) }));
    try std.testing.expect(!solicited.permits(.{ .ip4 = .loopback(3000) }));
    try std.testing.expect(solicited.permits(.{ .ip4 = .loopback(3001) }));
}

fn test_unstarted(io: Io) !*Multiplexer {
    const mux = try std.testing.allocator.create(Multiplexer);
    errdefer std.testing.allocator.destroy(mux);
    in_place.assign_defaults(@TypeOf(mux.*), mux);
    try mux.router.bind(mux.embedded.region(), 0x5eed);
    mux.router.last_now_us = try now_us(io);
    return mux;
}

test "uTP multiplexer: solicited filter keeps routing established peers past its capacity" {
    const io = testing_io;
    const mux = try test_unstarted(io);
    defer std.testing.allocator.destroy(mux);
    mux.solicited = .{ .filter = .solicited_only };
    const peer: Io.net.IpAddress = .{ .ip4 = .loopback(2000) };
    const token = try mux.router.reserve_outgoing(.{
        .address = peer,
        .connection_id = 70,
        .finish_us = try now_us(io) + 1000000,
    }, try now_us(io));
    mux.solicited.note(peer);
    for (0..solicited_max + 1) |index| {
        mux.solicited.note(.{ .ip4 = .loopback(@intCast(3000 + index)) });
    }
    try std.testing.expect(!mux.solicited.permits(peer));
    var bytes: [64]u8 = undefined;
    const data = try test_packet(&bytes, .data, 70, 1, "live");
    try std.testing.expect(try mux.route(io, peer, data, .routed) == null);
    try std.testing.expectEqual(@as(u8, 1), (try mux.router.checked(token)).count);
    const unknown = try test_packet(&bytes, .data, 72, 1, "lost");
    try std.testing.expect(try mux.route(io, peer, unknown, .routed) == null);
    const syn = try test_packet(&bytes, .syn, 90, 1, &.{});
    try std.testing.expect(try mux.route(io, peer, syn, .routed) == null);
    try std.testing.expectEqual(@as(u64, 2), mux.router.counters.filtered);
    try std.testing.expectEqual(@as(u64, 0), mux.router.counters.created);
}

test "uTP multiplexer: one source address cannot fill the pending SYN table" {
    const fixture = try SessionRouter.create();
    defer fixture.destroy();
    const router = &fixture.router;
    const source: Io.net.IpAddress = .{ .ip4 = .loopback(4000) };
    for (0..pending_per_source_max) |index| {
        const id: u16 = @intCast(100 + index * 10);
        try std.testing.expect(try test_queue_syn(router, source, id, 1) == .created);
    }
    try std.testing.expect(try test_queue_syn(router, source, 500, 2) == .dropped);
    try std.testing.expectEqual(@as(u64, 1), router.snapshot().full);
    const other: Io.net.IpAddress = .{ .ip4 = .loopback(4001) };
    try std.testing.expect(try test_queue_syn(router, other, 500, 3) == .created);
    try std.testing.expectEqual(@as(u16, pending_per_source_max + 1), router.snapshot().pending);
    _ = router.accept() orelse return error.TestAcceptMissing;
    try std.testing.expect(try test_queue_syn(router, source, 600, 4) == .created);
    try fuzz_invariants(router);
}

test "uTP multiplexer: reused endpoints start idle and stale owners keep new flags" {
    const io = testing_io;
    const mux = try test_unstarted(io);
    defer std.testing.allocator.destroy(mux);
    const peer: Io.net.IpAddress = .{ .ip4 = .loopback(2000) };
    const finish_us = try now_us(io) + 1000000;
    const first = try mux.router.reserve_outgoing(.{
        .address = peer,
        .connection_id = 10,
        .finish_us = finish_us,
    }, try now_us(io));
    mux.router.entries[first.index].reading = true;
    mux.router.entries[first.index].sending = true;
    try std.testing.expect(mux.router.release(first));
    const second = try mux.router.reserve_outgoing(.{
        .address = peer,
        .connection_id = 20,
        .finish_us = finish_us,
    }, try now_us(io));
    try std.testing.expectEqual(first.index, second.index);
    const entry = &mux.router.entries[second.index];
    try std.testing.expect(!entry.reading and !entry.sending);
    entry.sending = true;
    mux.send_count = 2;
    mux.end_send(.{ .owner = mux, .index = first.index, .generation = first.generation }, io);
    try std.testing.expect(entry.sending);
    mux.end_send(.{ .owner = mux, .index = second.index, .generation = second.generation }, io);
    try std.testing.expect(!entry.sending);
    try std.testing.expectEqual(@as(u16, 0), mux.send_count);
}

const TestPeerFilter = struct {
    blocked: Io.net.IpAddress,
    checks: u32 = 0,

    fn filter(self: *TestPeerFilter) PeerFilter {
        return .{ .context = self, .allows = allows };
    }

    fn allows(context: *anyopaque, io: Io, address: Io.net.IpAddress) bool {
        _ = io;
        const self: *TestPeerFilter = @ptrCast(@alignCast(context));
        self.checks += 1;
        return !address.eql(&self.blocked);
    }
};

fn await_filtered_peers(io: Io, mux: *Multiplexer, expected: u64) !void {
    for (0..400) |_| {
        if (mux.snapshot(io).filtered_peers >= expected) return;
        try io.sleep(.fromMilliseconds(5), .awake);
    }
    return error.FilteredSynNotObserved;
}

test "uTP multiplexer: peer filter drops blocked inbound SYN and admits allowed peers" {
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const setup_io = testing_io;
    const blocked = try local.bind(setup_io, .{ .mode = .dgram, .protocol = .udp });
    defer blocked.close(setup_io);
    const allowed = try local.bind(setup_io, .{ .mode = .dgram, .protocol = .udp });
    defer allowed.close(setup_io);
    var peer_filter: TestPeerFilter = .{ .blocked = blocked.address };
    const real = try Real.init_filtered(peer_filter.filter());
    defer real.deinit();
    const io = real.runtime.io();
    const bound = try real.mux.address(io);
    try test_send_syn(io, blocked, bound, 30);
    try await_filtered_peers(io, real.mux, 1);
    try std.testing.expectError(error.Timeout, real.mux.accept(io, try now_us(io) + 50000));
    try test_send_syn(io, allowed, bound, 30);
    const handle = try real.mux.accept(io, try now_us(io) + 500000);
    var output: [64]u8 = undefined;
    const initial = try real.mux.inspect(handle, io, &output);
    try std.testing.expect(initial.address.eql(&allowed.address));
    const snapshot = real.mux.snapshot(io);
    try std.testing.expectEqual(@as(u64, 1), snapshot.filtered_peers);
    try std.testing.expectEqual(@as(u64, 1), snapshot.created);
    try std.testing.expectEqual(@as(u64, 2), snapshot.received);
    real.mux.release(handle, io);
}

test "uTP multiplexer: peer filter refuses blocked outgoing reservations only" {
    const blocked: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 127, 0, 0, 1 }, .port = 6881 } };
    var peer_filter: TestPeerFilter = .{ .blocked = blocked };
    const real = try Real.init_filtered(peer_filter.filter());
    defer real.deinit();
    const io = real.runtime.io();
    const finish_us = try now_us(io) + 500000;
    try std.testing.expectError(error.IpAddressBlocked, real.mux.reserve_outgoing(io, .{
        .address = blocked,
        .connection_id = 40,
        .finish_us = finish_us,
    }));
    try std.testing.expectEqual(@as(u16, 0), real.mux.snapshot(io).active);
    var allowed = blocked;
    allowed.ip4.port = 6882;
    const handle = try real.mux.reserve_outgoing(io, .{
        .address = allowed,
        .connection_id = 40,
        .finish_us = finish_us,
    });
    const initial = try real.mux.claim_outgoing(handle, io);
    try std.testing.expect(initial.address.eql(&allowed));
    try std.testing.expectEqual(@as(u32, 2), peer_filter.checks);
    real.mux.release(handle, io);
}

test "uTP multiplexer: controller filter adapts IP filter controller decisions" {
    const io = testing_io;
    const controller = try std.testing.allocator.create(ip_filter_controller.Controller);
    defer std.testing.allocator.destroy(controller);
    in_place.assign_defaults(@TypeOf(controller.*), controller);
    const blocked: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 192, 0, 2, 9 }, .port = 6881 } };
    const allowed: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 192, 0, 2, 10 }, .port = 6881 } };
    _ = try controller.configure(io, &.{try ip_filter.Range.addresses(blocked, blocked)});
    const filter = controller_filter(controller);
    try std.testing.expect(filter.rejects(io, blocked));
    try std.testing.expect(!filter.rejects(io, allowed));
    const mapped = try Io.net.IpAddress.parse("::ffff:192.0.2.9", 6881);
    try std.testing.expect(filter.rejects(io, mapped));
}

const SessionRouter = TestRouterType(capacity_session);

test "uTP multiplexer: capacities validate bounds and regions report exact memory" {
    try capacity_embedded.validate();
    try capacity_session.validate();
    const largest: Capacity = .{
        .endpoints = endpoints_capacity_max,
        .pending = pending_capacity_max,
        .tombstones = tombstones_capacity_max,
        .datagrams = datagrams_capacity_max,
    };
    try largest.validate();
    for ([_]Capacity{
        .{ .endpoints = 0, .pending = 1, .tombstones = 1, .datagrams = 64 },
        .{ .endpoints = 513, .pending = 1, .tombstones = 1, .datagrams = 64 },
        .{ .endpoints = 1, .pending = 0, .tombstones = 1, .datagrams = 64 },
        .{ .endpoints = 1, .pending = 65, .tombstones = 1, .datagrams = 64 },
        .{ .endpoints = 1, .pending = 1, .tombstones = 0, .datagrams = 64 },
        .{ .endpoints = 1, .pending = 1, .tombstones = 1, .datagrams = 63 },
        .{ .endpoints = 1, .pending = 1, .tombstones = 1, .datagrams = 32769 },
    }) |capacity| try std.testing.expectError(error.InvalidUtpMuxCapacity, capacity.validate());
    try std.testing.expectEqual(@as(usize, 1024), largest.lookup_len());
    try std.testing.expect(Capacity.endpoint_bytes() < 2048);
    try std.testing.expect(capacity_session.region_bytes() < 2 * 1024 * 1024);
    try std.testing.expect(largest.region_bytes() < 64 * 1024 * 1024);
    var heap = try HeapStorage.init(std.testing.allocator, capacity_session);
    defer heap.deinit(std.testing.allocator);
    try std.testing.expectEqual(capacity_session, try heap.region.capacity());
    var broken = heap.region;
    broken.lookup = broken.lookup[0 .. broken.lookup.len - 1];
    try std.testing.expectError(error.InvalidUtpMuxRegion, broken.capacity());
    broken = heap.region;
    broken.endpoints_free = broken.endpoints_free[1..];
    var router: Router = .{};
    try std.testing.expectError(error.InvalidUtpMuxRegion, router.bind(broken, 1));
    try std.testing.expectEqual(@as(usize, 0), router.entries.len);
    const mux = try std.testing.allocator.create(Multiplexer);
    defer std.testing.allocator.destroy(mux);
    in_place.assign_defaults(@TypeOf(mux.*), mux);
    try std.testing.expectError(error.InvalidUtpMuxRegion, mux.start(testing_io, .{
        .address = .{ .ip4 = .loopback(0) },
        .region = broken,
    }));
    try std.testing.expect(mux.socket == null and mux.task == null);
}

test "uTP multiplexer: session capacity exhaustion returns explicit errors without eviction" {
    const fixture = try SessionRouter.create();
    defer fixture.destroy();
    const router = &fixture.router;
    var tokens: [capacity_session.endpoints]Token = undefined;
    for (&tokens, 0..) |*token, index| {
        token.* = try router.reserve_outgoing(.{
            .address = .{ .ip4 = .loopback(@intCast(2000 + index)) },
            .connection_id = 10,
            .finish_us = 100,
        }, 1);
    }
    try std.testing.expectError(error.UtpMuxFull, router.reserve_outgoing(.{
        .address = .{ .ip4 = .loopback(3000) },
        .connection_id = 10,
        .finish_us = 100,
    }, 2));
    for (0..capacity_session.pending) |index| {
        const source: Io.net.IpAddress = .{ .ip4 = .loopback(@intCast(4000 + index)) };
        try std.testing.expect(try test_queue_syn(router, source, 10, 3) == .created);
    }
    try std.testing.expect(try test_queue_syn(router, .{ .ip4 = .loopback(5000) }, 10, 3) ==
        .dropped);
    try std.testing.expect(router.accept() == null);
    const snapshot = router.snapshot();
    try std.testing.expectEqual(capacity_session.endpoints, snapshot.active);
    try std.testing.expectEqual(capacity_session.pending, snapshot.pending);
    try std.testing.expectEqual(@as(u64, 1), snapshot.full);
    var bytes: [packet.header_bytes]u8 = undefined;
    for (tokens, 0..) |token, index| {
        const route = try router.ingest(.{
            .address = .{ .ip4 = .loopback(@intCast(2000 + index)) },
            .bytes = try test_packet(&bytes, .state, 10, 1, &.{}),
            .now_us = 4,
        });
        try std.testing.expectEqual(token.index, route.queued);
    }
    try fuzz_invariants(router);
    try std.testing.expect(router.release(tokens[5]));
    const accepted = router.accept() orelse return error.TestAcceptMissing;
    try std.testing.expectEqual(tokens[5].index, accepted.index);
    const expected: Io.net.IpAddress = .{ .ip4 = .loopback(4000) };
    try std.testing.expect((try router.checked(accepted)).address.eql(&expected));
    try std.testing.expect(router.accept() == null);
    try fuzz_invariants(router);
}

test "uTP multiplexer: crossed SYN against a full table stays pending and never steals the dial" {
    const fixture = try SessionRouter.create();
    defer fixture.destroy();
    const router = &fixture.router;
    const peer: Io.net.IpAddress = .{ .ip4 = .loopback(49001) };
    const dial = try router.reserve_outgoing(.{
        .address = peer,
        .connection_id = 10,
        .finish_us = 10_000_000,
    }, 1);
    var others: [capacity_session.endpoints - 1]Token = undefined;
    for (&others, 0..) |*token, index| {
        token.* = try router.reserve_outgoing(.{
            .address = .{ .ip4 = .loopback(@intCast(50000 + index)) },
            .connection_id = 7,
            .finish_us = 10_000_000,
        }, 1);
    }
    try std.testing.expect(try test_queue_syn(router, peer, 20, 2) == .created);
    try std.testing.expect(router.accept() == null);
    for ([_]u16{ 9, 10, 11 }) |id| {
        try std.testing.expect(try test_queue_syn(router, peer, id, 3) == .dropped);
    }
    try std.testing.expectEqual(@as(u64, 3), router.snapshot().ambiguous);
    var bytes: [packet.header_bytes + 1]u8 = undefined;
    const state = try test_packet(&bytes, .state, 10, 1, &.{});
    const routed = try router.ingest(.{ .address = peer, .bytes = state, .now_us = 4 });
    try std.testing.expectEqual(dial.index, routed.queued);
    var early_bytes: [packet.header_bytes + 1]u8 = undefined;
    const early = try test_packet(&early_bytes, .data, 21, 8, "x");
    try std.testing.expect(try router.ingest(.{ .address = peer, .bytes = early, .now_us = 5 }) ==
        .dropped);
    try std.testing.expectEqual(@as(u64, 1), router.snapshot().unknown);
    try std.testing.expectError(error.UtpConnectionCollision, router.reserve_outgoing(.{
        .address = peer,
        .connection_id = 21,
        .finish_us = 10_000_000,
    }, 6));
    try std.testing.expect(router.release(others[0]));
    const incoming = router.accept() orelse return error.TestAcceptMissing;
    const entry = try router.checked(incoming);
    try std.testing.expectEqual(Direction.incoming, entry.direction);
    try std.testing.expectEqual(@as(u16, 20), entry.syn_id);
    const late = try router.ingest(.{ .address = peer, .bytes = early, .now_us = 7 });
    try std.testing.expectEqual(incoming.index, late.queued);
    const again = try router.ingest(.{ .address = peer, .bytes = state, .now_us = 8 });
    try std.testing.expectEqual(dial.index, again.queued);
    try std.testing.expectEqual(@as(u8, 2), (try router.checked(dial)).count);
    try fuzz_invariants(router);
}

const LiveRoute = struct { address: Io.net.IpAddress, receive: u16, token: Token };

const HostileLoad = struct { live: []const LiveRoute, random: std.Random, now_us: u64 };

fn hostile_load(router: *Router, options: HostileLoad) !u64 {
    const live = options.live;
    const random = options.random;
    const kinds = [_]packet.Kind{ .data, .state, .fin, .reset };
    var bytes: [packet.header_bytes + 4]u8 = undefined;
    var dropped: u64 = 0;
    for (0..20000) |_| {
        const target = live[random.uintLessThan(usize, live.len)].address;
        const address: Io.net.IpAddress = if (random.boolean())
            target
        else
            .{ .ip4 = .loopback(random.intRangeAtMost(u16, 9000, 9015)) };
        const id = random.int(u16);
        const owned = for (live) |route| {
            if (route.address.eql(&address) and route.receive == id) break true;
        } else false;
        if (owned) continue;
        const kind = kinds[random.uintLessThan(usize, kinds.len)];
        const payload: []const u8 = if (kind == .data) "evil" else &.{};
        const encoded = try test_packet(&bytes, kind, id, random.int(u16), payload);
        const length = if (random.uintLessThan(u8, 8) == 0)
            random.uintLessThan(usize, encoded.len)
        else
            encoded.len;
        const route = try router.ingest(.{
            .address = address,
            .bytes = encoded[0..length],
            .now_us = options.now_us,
        });
        try std.testing.expect(route == .dropped);
        dropped += 1;
    }
    try std.testing.expectEqual(@as(u32, 0), router.snapshot().queued);
    return dropped;
}

fn deliver_live(router: *Router, live: []const LiveRoute, time_us: u64) !void {
    var bytes: [packet.header_bytes + 4]u8 = undefined;
    var output: [packet.header_bytes + 4]u8 = undefined;
    for (live) |route| {
        const encoded = try test_packet(&bytes, .data, route.receive, 1, "live");
        const delivered = try router.ingest(.{
            .address = route.address,
            .bytes = encoded,
            .now_us = time_us,
        });
        try std.testing.expectEqual(route.token.index, delivered.queued);
        const entry = try router.checked(route.token);
        try std.testing.expectEqualSlices(u8, encoded, try router.dequeue(entry, &output));
    }
}

test "uTP multiplexer: hostile unknown connection IDs under full load never reach live queues" {
    const fixture = try SessionRouter.create();
    defer fixture.destroy();
    const router = &fixture.router;
    var live: [capacity_session.endpoints]LiveRoute = undefined;
    const shared: Io.net.IpAddress = .{ .ip4 = .loopback(6000) };
    for (live[0 .. live.len / 2], 0..) |*route, index| {
        const id: u16 = @intCast(100 + index * 3);
        route.* = .{ .address = shared, .receive = id +% 1, .token = try test_add(
            router,
            shared,
            id,
            1,
        ) };
    }
    for (live[live.len / 2 ..], 0..) |*route, index| {
        const address: Io.net.IpAddress = .{ .ip4 = .loopback(@intCast(7000 + index)) };
        route.* = .{ .address = address, .receive = 65535, .token = try router.reserve_outgoing(.{
            .address = address,
            .connection_id = 65535,
            .finish_us = 1_000_000,
        }, 1) };
    }
    var prng = std.Random.DefaultPrng.init(0x7e57_0032);
    const dropped = try hostile_load(router, .{
        .live = &live,
        .random = prng.random(),
        .now_us = 10,
    });
    const snapshot = router.snapshot();
    try std.testing.expectEqual(dropped, snapshot.unknown + snapshot.malformed);
    try deliver_live(router, &live, 11);
    var remaining: usize = live.len;
    while (remaining > live.len / 4) {
        const index = prng.random().uintLessThan(usize, remaining);
        try std.testing.expect(router.release(live[index].token));
        live[index] = live[remaining - 1];
        remaining -= 1;
        try fuzz_invariants(router);
    }
    _ = try hostile_load(router, .{
        .live = live[0..remaining],
        .random = prng.random(),
        .now_us = 12,
    });
    try deliver_live(router, live[0..remaining], 13);
    try std.testing.expectEqual(@as(u16, @intCast(remaining)), router.snapshot().active);
}

const echo_streams_count = capacity_session.endpoints;
const echo_payload_bytes = 12 * 1024;
const echo_timeout_us = 20_000_000;

const EchoPeer = struct {
    workspace: @import("stream.zig").Workspace,
    payload: [echo_payload_bytes]u8,
    received: [echo_payload_bytes]u8,
    failure: ?anyerror,
    done: bool,

    fn client(self: *EchoPeer, io: Io, address: Io.net.IpAddress) void {
        self.client_exchange(io, address) catch |err| {
            self.failure = err;
        };
    }

    fn client_exchange(self: *EchoPeer, io: Io, address: Io.net.IpAddress) !void {
        const Stream = @import("stream.zig").Stream;
        const finish_us = try now_us(io) + echo_timeout_us;
        var stream = try Stream.connect(io, .{
            .address = address,
            .timeout_ms = 20000,
            .finish_us = finish_us,
        }, &self.workspace);
        defer stream.deinit();
        try stream.write_all_until(&self.payload, finish_us);
        try stream.read_all_until(&self.received, finish_us);
        if (!std.mem.eql(u8, &self.payload, &self.received)) return error.TestEchoMismatch;
        try stream.finish_until(finish_us);
        self.done = true;
    }

    fn server(self: *EchoPeer, io: Io, handle: Handle) void {
        self.server_exchange(io, handle) catch |err| {
            self.failure = err;
        };
    }

    fn server_exchange(self: *EchoPeer, io: Io, handle: Handle) !void {
        const Stream = @import("stream.zig").Stream;
        const finish_us = try now_us(io) + echo_timeout_us;
        var stream = try Stream.from_multiplexer(io, handle, .{
            .timeout_ms = 20000,
            .finish_us = finish_us,
        }, &self.workspace);
        defer stream.deinit();
        try stream.read_all_until(&self.received, finish_us);
        try stream.write_all_until(&self.received, finish_us);
        try stream.finish();
        self.done = true;
    }
};

const HostileSender = struct {
    stop: std.atomic.Value(bool) = .init(false),
    sent: u64 = 0,

    fn run(self: *HostileSender, io: Io, destination: Io.net.IpAddress) void {
        const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        const socket = local.bind(io, .{ .mode = .dgram, .protocol = .udp }) catch return;
        defer socket.close(io);
        var prng = std.Random.DefaultPrng.init(0x4057_11e);
        const random = prng.random();
        const kinds = [_]packet.Kind{ .data, .state, .fin, .reset };
        var bytes: [packet.header_bytes + 8]u8 = undefined;
        while (!self.stop.load(.acquire)) {
            const kind = kinds[random.uintLessThan(usize, kinds.len)];
            const payload: []const u8 = if (kind == .data) "hostile!" else &.{};
            const encoded = test_packet(
                &bytes,
                kind,
                random.int(u16),
                random.int(u16),
                payload,
            ) catch return;
            const finish_us = (now_us(io) catch return) + 100000;
            socket.sendTimeout(io, &destination, encoded, deadline(finish_us)) catch {};
            self.sent += 1;
            if (self.sent % 16 == 0) io.sleep(.fromMilliseconds(1), .awake) catch return;
        }
    }
};

fn echo_accept_all(mux: *Multiplexer, io: Io, servers: []EchoPeer, group: *Io.Group) !void {
    const finish_us = try now_us(io) + echo_timeout_us;
    for (servers) |*server| {
        const handle = try mux.accept(io, finish_us);
        try group.concurrent(io, EchoPeer.server, .{ server, io, handle });
    }
}

fn echo_prepare(peers: []EchoPeer) void {
    for (peers, 0..) |*peer, index| {
        for (&peer.payload, 0..) |*byte, offset| byte.* = @truncate(offset * 31 + index * 7);
        peer.failure = null;
        peer.done = false;
    }
}

test "uTP multiplexer: 32 concurrent streams share one port with byte exact echo under attack" {
    const Runtime = @import("../../io/runtime.zig").Runtime;
    const allocator = std.testing.allocator;
    const runtime = try allocator.create(Runtime);
    defer allocator.destroy(runtime);
    try runtime.init();
    defer runtime.deinit();
    const io = runtime.io();
    var storage = try HeapStorage.init(allocator, capacity_session);
    defer storage.deinit(allocator);
    const mux = try allocator.create(Multiplexer);
    defer allocator.destroy(mux);
    in_place.assign_defaults(@TypeOf(mux.*), mux);
    try mux.start(io, .{ .address = .{ .ip4 = .loopback(0) }, .region = storage.region });
    defer mux.stop(io) catch {};
    const peers = try allocator.alloc(EchoPeer, echo_streams_count * 2);
    defer allocator.free(peers);
    echo_prepare(peers);
    const clients = peers[0..echo_streams_count];
    const servers = peers[echo_streams_count..];
    const bound = try mux.address(io);
    var hostile: HostileSender = .{};
    var group: Io.Group = .init;
    defer group.cancel(io);
    try group.concurrent(io, HostileSender.run, .{ &hostile, io, bound });
    for (clients) |*client| try group.concurrent(io, EchoPeer.client, .{ client, io, bound });
    const accepted = echo_accept_all(mux, io, servers, &group);
    for (0..echo_timeout_us / 1000) |_| {
        const finished = for (peers) |*peer| {
            if (!peer.done and peer.failure == null) break false;
        } else true;
        if (finished) break;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    hostile.stop.store(true, .release);
    try group.await(io);
    try accepted;
    for (peers) |*peer| try std.testing.expectEqual(@as(?anyerror, null), peer.failure);
    for (servers) |*server| try std.testing.expect(server.done);
    const snapshot = mux.snapshot(io);
    try std.testing.expectEqual(@as(u64, echo_streams_count), snapshot.accepted);
    try std.testing.expect(hostile.sent != 0 and snapshot.unknown != 0);
    try std.testing.expectEqual(@as(u16, 0), snapshot.active);
    try std.testing.expectEqual(@as(u32, 0), snapshot.queued);
}
