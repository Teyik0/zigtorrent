const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const pex = @import("../peer/pex.zig");
const peer_priority = @import("../peer/peer_priority.zig");
const bencode = @import("../bencode.zig");
const resume_controls = @import("resume_controls.zig");
const dial_control = @import("dial_control.zig");
const peer_wait = @import("peer_wait.zig");

pub const peers_max = 255;
pub const source_peers_max = pex.changes_max;
pub const pex_peers_max = 2 * source_peers_max;
pub const Status = enum { queued, active, done, dropped, transport_skipped, banned };
pub const Entry = struct { index: u8, address: Io.net.IpAddress };
pub const PeerKey = u32;
pub const Generation = u16;
pub const Record = struct {
    address: Io.net.IpAddress = .{ .ip4 = .loopback(0) },
    status: Status = .queued,
    source: ?u8 = null,
    source_count: u8 = 0,
    flags: u8 = 0,
    incoming: bool = false,
    fail_count: u8 = 0,
    failed_ms: i64 = 0,
    held_by: ?PeerKey = null,
};

pub const Admission = struct { index: u8, recycled: bool };

pub const PendingOptions = struct {
    direct: []const Io.net.IpAddress = &.{},
    utp_only: bool = false,
};

const AnyAddress = struct {
    pub fn allows(_: AnyAddress, _: Io.net.IpAddress) bool {
        return true;
    }
};

pub const Retained = struct {
    ready: *bool,
    pool: *Pool,

    pub fn load(self: Retained) ?*const Pool {
        if (!self.ready.*) return null;
        return self.pool;
    }

    pub fn store(self: Retained, pool: *const Pool) void {
        self.pool.* = pool.*;
        self.ready.* = true;
    }
};

pub const Pool = struct {
    records: [peers_max]Record = undefined,
    len: u8 = 0,
    pex_len: u8 = 0,
    priority_local: ?Io.net.IpAddress = null,
    bans: ?*const resume_controls.Bans = null,
    records_limit: u8 = peers_max,
    source_limit: u8 = source_peers_max,
    dial_policy: ?dial_control.Policy = null,
    clock_ms: i64 = 0,
    generations: [peers_max]Generation = @splat(0),

    fn occupy(self: *Pool, index: u8, record: Record) void {
        std.debug.assert(index <= self.len and index < peers_max);
        self.records[index] = record;
        self.generations[index] +%= 1;
        if (index == self.len) self.len += 1;
    }

    pub fn peer_key(self: *const Pool, index: u8) PeerKey {
        std.debug.assert(index < self.len);
        return @as(PeerKey, self.generations[index]) << 8 | index;
    }

    pub fn key_index(self: *const Pool, key: PeerKey) ?u8 {
        const index: u8 = @truncate(key);
        if (index >= self.len) return null;
        if (self.peer_key(index) != key) return null;
        return index;
    }

    fn dialable(self: *const Pool, record: Record) bool {
        const policy = self.dial_policy orelse return true;
        if (policy.privileged_ports_blocked and record.address.getPort() < 1024) return false;
        if (record.fail_count == 0) return true;
        if (record.fail_count >= policy.failcount_max) return false;
        const wait_ms = @as(i64, record.fail_count) * policy.reconnect_ms_min;
        return self.clock_ms - record.failed_ms >= wait_ms;
    }

    fn exhausted(self: *const Pool, record: Record) bool {
        const policy = self.dial_policy orelse return false;
        return record.fail_count >= policy.failcount_max;
    }

    pub fn record_failure(self: *Pool, index: u8, now_ms: i64) void {
        std.debug.assert(index < self.len);
        const record = &self.records[index];
        if (record.fail_count < dial_control.failcount_limit) record.fail_count += 1;
        record.failed_ms = now_ms;
    }

    pub fn refill(self: *Pool, initial: []const Io.net.IpAddress, start_index: usize) !void {
        if (initial.len > peers_max) return error.TooManyPeers;
        if (start_index != 0 and start_index >= initial.len) return error.InvalidPeerIndex;
        self.reset_epoch();
        self.priority_local = null;
        self.bans = null;
        for (0..initial.len) |offset| {
            const address = initial[(start_index + offset) % initial.len];
            if (self.find_endpoint(address)) |known| {
                const record = &self.records[known];
                if (record.status == .transport_skipped) record.status = .queued;
                continue;
            }
            const index = self.vacancy() orelse continue;
            self.occupy(index, .{ .address = address });
        }
    }

    fn vacancy(self: *Pool) ?u8 {
        if (self.len < peers_max) return self.len;
        for (self.records[0..self.len], 0..) |record, index| {
            if (record.status == .active or record.source_count != 0) continue;
            if (!self.exhausted(record)) continue;
            if (record.source) |source| self.records[source].source_count -|= 1;
            if (record.source != null) self.pex_len -|= 1;
            return @intCast(index);
        }
        return null;
    }

    pub fn trim(self: *Pool, limit: u32) void {
        if (self.len <= limit) return;
        self.len = @intCast(limit);
        self.pex_len = 0;
        for (self.records[0..self.len]) |*record| record.source_count = 0;
        for (self.records[0..self.len]) |*record| {
            const source = record.source orelse continue;
            if (source >= self.len) {
                record.source = null;
                continue;
            }
            self.records[source].source_count +|= 1;
            self.pex_len +|= 1;
        }
    }

    fn limited(self: *const Pool) bool {
        return self.records_limit < peers_max and self.len >= self.records_limit;
    }

    pub fn refused(self: *const Pool, address: Io.net.IpAddress) bool {
        const bans = self.bans orelse return false;
        return bans.banned(address);
    }

    fn retire_refused(self: *Pool) void {
        if (self.bans == null) return;
        for (self.records[0..self.len]) |*record| {
            const waiting = record.status == .queued or record.status == .transport_skipped or
                record.status == .dropped or record.status == .done;
            if (waiting and self.refused(record.address)) record.status = .banned;
        }
    }

    pub fn pending_count(self: *const Pool, options: PendingOptions) !usize {
        if (options.direct.len > peers_max) return error.TooManyPeers;
        var count: usize = 0;
        for (self.records[0..self.len]) |record| {
            if (record.status != .queued or self.refused(record.address)) continue;
            if (options.utp_only and record.source != null and record.flags & 4 == 0) continue;
            count += 1;
        }
        direct: for (options.direct, 0..) |address, index| {
            if (self.refused(address)) continue;
            if (self.find_endpoint(address)) |known| {
                const record = self.records[known];
                if (record.status == .banned) continue;
                const revived = record.status == .transport_skipped or record.status == .dropped;
                const promoted = record.status == .queued and options.utp_only and
                    record.source != null and record.flags & 4 == 0;
                if (!revived and !promoted) continue;
            }
            for (options.direct[0..index]) |previous| {
                if (previous.eql(&address)) continue :direct;
            }
            count += 1;
        }
        return count;
    }

    pub fn init(initial: []const Io.net.IpAddress, start_index: usize) !Pool {
        if (initial.len > peers_max) return error.TooManyPeers;
        if (start_index != 0 and start_index >= initial.len) return error.InvalidPeerIndex;
        var pool: Pool = .{};
        for (0..initial.len) |offset| {
            const address = initial[(start_index + offset) % initial.len];
            if (pool.find_endpoint(address) != null) continue;
            pool.occupy(pool.len, .{ .address = address });
        }
        return pool;
    }

    pub fn admit_direct(self: *Pool, address: Io.net.IpAddress) !u8 {
        if (address.getPort() == 0) return error.InvalidPort;
        if (self.find_endpoint(address)) |index| {
            const record = &self.records[index];
            if (record.status != .active and self.refused(address)) record.status = .banned;
            if (record.status == .banned) return index;
            record.source = null;
            record.flags = 0;
            record.fail_count = 0;
            if (record.status != .active) record.incoming = false;
            if (record.status == .transport_skipped or record.status == .dropped)
                record.status = .queued;
            return index;
        }
        if (self.len == peers_max) return error.TooManyPeers;
        const index = self.len;
        const status: Status = if (self.refused(address)) .banned else .queued;
        self.occupy(index, .{ .address = address, .status = status });
        return index;
    }

    pub fn admit_incoming(self: *Pool, address: Io.net.IpAddress) !Admission {
        if (address.getPort() == 0) return error.InvalidPort;
        if (self.banned_ip(address) or self.refused(address)) return error.IpAddressBanned;
        if (self.find_endpoint(address)) |index| {
            const record = &self.records[index];
            if (record.status == .active) return error.DuplicateConnection;
            record.status = .active;
            return .{ .index = index, .recycled = false };
        }
        const index = self.len;
        const record: Record = .{ .address = address, .status = .active, .incoming = true };
        if (index < peers_max) {
            self.occupy(index, record);
            return .{ .index = index, .recycled = false };
        }
        const reusable = self.retired_incoming(address) orelse return error.TooManyPeers;
        self.occupy(reusable, record);
        return .{ .index = reusable, .recycled = true };
    }

    pub fn banned_ip(self: *const Pool, address: Io.net.IpAddress) bool {
        for (self.records[0..self.len]) |record| {
            if (record.status == .banned and same_ip(record.address, address)) return true;
        }
        return false;
    }

    pub fn learn_listen_port(self: *Pool, index: u8, port: u16) !?Io.net.IpAddress {
        if (index >= self.len) return error.InvalidPeerIndex;
        const record = &self.records[index];
        if (!record.incoming or port == 0) return null;
        var listening = record.address;
        listening.setPort(port);
        if (self.find_endpoint(listening)) |known| {
            if (known != index) {
                const other = &self.records[known];
                if (other.status == .queued) other.status = .done;
                if (other.status == .done) self.hold(known, index);
                return listening;
            }
        }
        record.address = listening;
        record.incoming = false;
        return listening;
    }

    fn retired_incoming(self: *const Pool, address: Io.net.IpAddress) ?u8 {
        var fallback: ?u8 = null;
        for (self.records[0..self.len], 0..) |record, index| {
            if (!record.incoming or record.status != .dropped) continue;
            if (record.source_count != 0) continue;
            if (same_ip(record.address, address)) return @intCast(index);
            if (fallback == null) fallback = @intCast(index);
        }
        return fallback;
    }

    pub fn retry_direct(self: *Pool, address: Io.net.IpAddress) !void {
        if (self.find_endpoint(address) == null and (self.limited() or self.len == peers_max))
            return;
        const index = try self.admit_direct(address);
        if (self.records[index].status == .done) self.records[index].status = .queued;
    }

    pub fn activate(self: *Pool, index: u8) !void {
        if (index >= self.len or self.records[index].status == .active)
            return error.InvalidPeerIndex;
        if (self.records[index].status == .banned or self.refused(self.records[index].address))
            return error.PeerBanned;
        self.records[index].status = .active;
    }

    pub fn restart(self: *Pool) !void {
        for (self.records[0..self.len]) |record|
            if (record.status == .active) return error.InvalidPeerIndex;
        self.requeue_done();
    }

    pub fn requeue_done(self: *Pool) void {
        for (self.records[0..self.len]) |*record| {
            if (record.status == .done and !record.incoming) record.status = .queued;
        }
    }

    pub fn hold(self: *Pool, index: u8, holder: u8) void {
        std.debug.assert(index < self.len and holder < self.len and index != holder);
        self.records[index].held_by = self.peer_key(holder);
    }

    fn held(self: *const Pool, record: Record) bool {
        const key = record.held_by orelse return false;
        const holder = self.key_index(key) orelse return false;
        const status = self.records[holder].status;
        return status == .active or status == .banned;
    }

    pub fn requeue_due(self: *Pool, now_ms: i64) bool {
        var requeued = false;
        for (self.records[0..self.len]) |*record| {
            if (record.status != .done or record.incoming or self.refused(record.address)) continue;
            if (self.held(record.*)) continue;
            const wait_ms = peer_wait.retry_delay_ms(record.fail_count -| 1);
            if (now_ms - record.failed_ms < wait_ms) continue;
            record.status = .queued;
            record.held_by = null;
            requeued = true;
        }
        return requeued;
    }

    pub fn prioritize(self: *Pool, local: Io.net.IpAddress) void {
        self.priority_local = local;
    }

    pub fn peek(self: *const Pool) ?Entry {
        return self.peek_allowed(AnyAddress{});
    }

    pub fn peek_allowed(self: *const Pool, filter: anytype) ?Entry {
        var best: ?u8 = null;
        var best_priority: u32 = 0;
        for (self.records[0..self.len], 0..) |record, index| {
            if (record.status != .queued or self.refused(record.address)) continue;
            if (!self.dialable(record)) continue;
            if (!filter.allows(record.address)) continue;
            const local = self.priority_local orelse return .{
                .index = @intCast(index),
                .address = record.address,
            };
            const value = peer_priority.priority(local, record.address) catch 0;
            if (best == null or value > best_priority) {
                best = @intCast(index);
                best_priority = value;
            }
        }
        const index = best orelse return null;
        return .{ .index = index, .address = self.records[index].address };
    }

    pub fn next(self: *Pool) ?Entry {
        return self.next_allowed(AnyAddress{});
    }

    pub fn next_allowed(self: *Pool, filter: anytype) ?Entry {
        self.retire_refused();
        const entry = self.peek_allowed(filter) orelse return null;
        self.records[entry.index].status = .active;
        return entry;
    }

    pub fn ban(self: *Pool, index: u8) !Io.net.IpAddress {
        if (index >= self.len) return error.InvalidPeerIndex;
        self.records[index].status = .banned;
        return self.records[index].address;
    }

    pub fn finish(self: *Pool, index: u8) void {
        std.debug.assert(index < self.len);
        if (self.records[index].status == .banned) return;
        std.debug.assert(self.records[index].status == .active);
        self.records[index].status = if (self.records[index].incoming) .dropped else .done;
    }

    pub fn requeue(self: *Pool, index: u8) void {
        std.debug.assert(index < self.len);
        std.debug.assert(self.records[index].status == .active);
        self.records[index].status = .queued;
    }

    pub fn reset_epoch(self: *Pool) void {
        for (self.records[0..self.len]) |*record| {
            if (record.status != .active and record.status != .done) continue;
            record.status = if (record.incoming) .dropped else .queued;
        }
    }

    pub fn skip_transport(self: *Pool, index: u8) void {
        std.debug.assert(index < self.len);
        if (self.records[index].status == .banned) return;
        std.debug.assert(self.records[index].status == .active);
        self.records[index].status = .transport_skipped;
    }

    pub fn apply(self: *Pool, source_index: u8, message: pex.Message) !bool {
        if (source_index >= self.len or self.records[source_index].status != .active) {
            return error.InvalidPeerIndex;
        }
        try validate_message(message);
        var next_pool = self.*;
        try next_pool.apply_drops(source_index, message);
        const length_before = next_pool.len;
        for (message.added) |contacts| {
            for (0..contacts.count()) |index| {
                try next_pool.add(source_index, try contacts.get(index));
            }
        }
        self.* = next_pool;
        return self.len != length_before;
    }

    fn add(self: *Pool, source_index: u8, peer: pex.Peer) !void {
        if (self.find_endpoint(peer.address) != null or self.refused(peer.address)) return;
        if (local_address(peer.address) and !local_address(self.records[source_index].address)) {
            return error.PexForbiddenAddress;
        }
        for (self.records[0..self.len]) |record| {
            if (record.source != null and same_ip(record.address, peer.address)) return;
        }
        if (self.limited()) return;
        if (self.source_limit < source_peers_max and
            self.records[source_index].source_count >= self.source_limit) return;
        if (self.saturated()) return;
        if (self.records[source_index].source_count == source_peers_max) {
            return error.PexSourceCapacityExceeded;
        }
        self.occupy(self.len, .{
            .address = peer.address,
            .source = source_index,
            .flags = peer.flags,
        });
        self.records[source_index].source_count += 1;
        self.pex_len += 1;
    }

    pub fn saturated(self: *const Pool) bool {
        return self.len == peers_max or self.pex_len == pex_peers_max;
    }

    fn apply_drops(self: *Pool, source_index: u8, message: pex.Message) !void {
        for (message.dropped) |contacts| {
            for (0..contacts.count()) |index| {
                const peer = try contacts.get(index);
                for (self.records[0..self.len]) |*record| {
                    if (record.source != source_index) continue;
                    if (record.status != .queued and record.status != .transport_skipped) continue;
                    if (record.address.eql(&peer.address)) record.status = .dropped;
                }
            }
        }
    }

    fn find_endpoint(self: *const Pool, address: Io.net.IpAddress) ?u8 {
        for (self.records[0..self.len], 0..) |record, index| {
            if (record.address.eql(&address)) return @intCast(index);
        }
        return null;
    }
};

test "peer candidates: finished peers are redialed with their own delay" {
    var pool = try Pool.init(&.{
        .{ .ip4 = .loopback(6001) },
        .{ .ip4 = .loopback(6002) },
    }, 0);
    for (0..2) |index| {
        try pool.activate(@intCast(index));
        pool.record_failure(@intCast(index), 1000);
        pool.finish(@intCast(index));
    }
    pool.record_failure(1, 1000);
    try std.testing.expect(!pool.requeue_due(1999));
    try std.testing.expect(pool.requeue_due(2000));
    try std.testing.expectEqual(Status.queued, pool.records[0].status);
    try std.testing.expectEqual(Status.done, pool.records[1].status);
    try std.testing.expect(!pool.requeue_due(2999));
    try std.testing.expect(pool.requeue_due(3000));
}

test "peer candidates: banned and incoming peers are never redialed" {
    const io = testing_io;
    const refused: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 192, 0, 2, 7 }, .port = 6003 } };
    var pool = try Pool.init(&.{ .{ .ip4 = .loopback(6001) }, refused }, 0);
    for (0..2) |index| {
        try pool.activate(@intCast(index));
        pool.finish(@intCast(index));
    }
    _ = try pool.ban(0);
    var records: resume_controls.BanRecords = undefined;
    var bans: resume_controls.Bans = .{};
    bans.bind(&records);
    try std.testing.expect(try bans.ban(io, refused));
    pool.bans = &bans;
    const caller: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 192, 0, 2, 8 }, .port = 6002 } };
    const incoming = (try pool.admit_incoming(caller)).index;
    pool.finish(incoming);
    try std.testing.expect(!pool.requeue_due(100_000));
    try std.testing.expect(pool.next() == null);
    try std.testing.expectEqual(Status.banned, pool.records[0].status);
    try std.testing.expectEqual(Status.dropped, pool.records[incoming].status);
}

test "peer candidates: another address of a connected peer waits until that peer leaves" {
    var pool = try Pool.init(&.{
        .{ .ip4 = .loopback(6001) },
        .{ .ip4 = .loopback(6002) },
    }, 0);
    for (0..2) |index| try pool.activate(@intCast(index));
    pool.hold(1, 0);
    pool.record_failure(1, 1000);
    pool.finish(1);
    try std.testing.expect(!pool.requeue_due(100_000));
    pool.record_failure(0, 100_000);
    pool.finish(0);
    try std.testing.expect(pool.requeue_due(100_500));
    try std.testing.expectEqual(Status.done, pool.records[0].status);
    try std.testing.expectEqual(Status.queued, pool.records[1].status);
    try std.testing.expect(pool.records[1].held_by == null);
}

test "peer candidates: another address of a banned peer is not redialed" {
    var pool = try Pool.init(&.{
        .{ .ip4 = .loopback(6001) },
        .{ .ip4 = .loopback(6002) },
    }, 0);
    for (0..2) |index| try pool.activate(@intCast(index));
    pool.hold(1, 0);
    pool.finish(1);
    _ = try pool.ban(0);
    try std.testing.expect(!pool.requeue_due(100_000));
}

test "peer candidates: a known address waits while its peer is connected to us" {
    const listening: Io.net.IpAddress = .{ .ip4 = .loopback(6881) };
    var pool = try Pool.init(&.{listening}, 0);
    const caller = (try pool.admit_incoming(.{ .ip4 = .loopback(50_000) })).index;
    _ = try pool.learn_listen_port(caller, 6881);
    try std.testing.expect(!pool.requeue_due(100_000));
    pool.finish(caller);
    try std.testing.expect(pool.requeue_due(100_000));
    try std.testing.expect(pool.next().?.address.eql(&listening));
}

pub fn eviction_target(
    local: Io.net.IpAddress,
    connected: []const ?Io.net.IpAddress,
    candidate: Io.net.IpAddress,
) ?usize {
    if (connected.len > peers_max) return null;
    var addresses: [peers_max]Io.net.IpAddress = undefined;
    var owners: [peers_max]usize = undefined;
    var count: usize = 0;
    for (connected, 0..) |entry, owner| {
        const address = entry orelse continue;
        _ = peer_priority.priority(local, address) catch continue;
        addresses[count] = address;
        owners[count] = owner;
        count += 1;
    }
    const lowest = (peer_priority.eviction_index(local, addresses[0..count]) catch
        return null) orelse return null;
    const replace = peer_priority.should_replace(local, addresses[lowest], candidate) catch
        return null;
    return if (replace) owners[lowest] else null;
}

fn validate_message(message: pex.Message) !void {
    if (message.added_count() > pex.peers_max or message.dropped_count() > pex.peers_max) {
        return error.TooManyPexPeers;
    }
    for (message.added ++ message.dropped) |contacts| {
        const stride: usize = if (contacts.ipv6) 18 else 6;
        if (contacts.bytes.len % stride != 0) return error.PexInvalidContacts;
        if (contacts.flags.len != 0 and contacts.flags.len != contacts.count()) {
            return error.PexInvalidFlags;
        }
        for (0..contacts.count()) |index| _ = try contacts.get(index);
    }
}

pub fn external_address(payload: []const u8, nodes: []bencode.Node) ?Io.net.IpAddress {
    const tree = bencode.parse_with_buffer(payload, nodes, .{}) catch return null;
    const index = tree.get(tree.root_index, "yourip") orelse return null;
    const node = tree.get_node(index) orelse return null;
    if (node.data != .string) return null;
    const bytes = tree.bytes(node.data.string) orelse return null;
    if (bytes.len == 4) return .{ .ip4 = .{ .bytes = bytes[0..4].*, .port = 0 } };
    if (bytes.len == 16) return .{ .ip6 = .{ .bytes = bytes[0..16].*, .port = 0 } };
    return null;
}

pub fn local_address(address: Io.net.IpAddress) bool {
    return switch (address) {
        .ip4 => |value| local_ipv4(value.bytes),
        .ip6 => |value| (value.bytes[0] & 0xfe) == 0xfc or
            (value.bytes[0] == 0xfe and (value.bytes[1] & 0x80) != 0) or
            (std.mem.allEqual(u8, value.bytes[0..15], 0) and value.bytes[15] == 1),
    };
}

fn local_ipv4(bytes: [4]u8) bool {
    return bytes[0] == 10 or bytes[0] == 127 or
        (bytes[0] == 172 and bytes[1] >= 16 and bytes[1] <= 31) or
        (bytes[0] == 192 and bytes[1] == 168) or
        (bytes[0] == 169 and bytes[1] == 254) or
        (bytes[0] == 100 and bytes[1] >= 64 and bytes[1] <= 127);
}

pub fn loopback(address: Io.net.IpAddress) bool {
    return switch (address) {
        .ip4 => |value| value.bytes[0] == 127,
        .ip6 => |value| std.mem.allEqual(u8, value.bytes[0..15], 0) and value.bytes[15] == 1 or
            std.mem.allEqual(u8, value.bytes[0..10], 0) and
                value.bytes[10] == 0xff and value.bytes[11] == 0xff and value.bytes[12] == 127,
    };
}

pub fn same_ip(left: Io.net.IpAddress, right: Io.net.IpAddress) bool {
    return switch (left) {
        .ip4 => |a| switch (right) {
            .ip4 => |b| std.mem.eql(u8, &a.bytes, &b.bytes),
            .ip6 => false,
        },
        .ip6 => |a| switch (right) {
            .ip4 => false,
            .ip6 => |b| std.mem.eql(u8, &a.bytes, &b.bytes),
        },
    };
}

fn test_contacts(output: []u8, first: u8, count: usize, port: u16) []const u8 {
    for (0..count) |index| {
        const bytes = output[index * 6 ..][0..6];
        @memcpy(bytes[0..4], &[_]u8{ 10, 0, 0, first + @as(u8, @intCast(index)) });
        std.mem.writeInt(u16, bytes[4..6], port, .big);
    }
    return output[0 .. count * 6];
}

fn test_message(added: []const u8, dropped: []const u8) pex.Message {
    return .{
        .added = .{ .{ .bytes = added }, .{ .ipv6 = true } },
        .dropped = .{ .{ .bytes = dropped }, .{ .ipv6 = true } },
    };
}

pub fn expect_pool_equal(expected: *const Pool, actual: *const Pool) !void {
    try std.testing.expectEqual(expected.len, actual.len);
    try std.testing.expectEqualDeep(
        expected.records[0..expected.len],
        actual.records[0..actual.len],
    );
    inline for (@typeInfo(Pool).@"struct".field_names) |name| {
        if (comptime std.mem.eql(u8, name, "records")) continue;
        try std.testing.expectEqualDeep(@field(expected, name), @field(actual, name));
    }
}

test "PEX candidates: pool equality reads only occupied records" {
    const pool = try Pool.init(&.{.{ .ip4 = .loopback(1) }}, 0);
    var copy = pool;
    copy.records[pool.len] = .{ .address = .{ .ip4 = .loopback(2) } };
    try expect_pool_equal(&pool, &copy);
}

test "retained candidates: an unset list loads nothing until a pool is stored" {
    var ready = false;
    var storage: Pool = undefined;
    const retained: Retained = .{ .ready = &ready, .pool = &storage };
    try std.testing.expect(retained.load() == null);
    const pool = try Pool.init(&.{.{ .ip4 = .loopback(5000) }}, 0);
    retained.store(&pool);
    const loaded = retained.load() orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u8, 1), loaded.len);
    try std.testing.expect(ready);
}

test "incoming candidates: accepted endpoints are active, never redialed and refused when banned" {
    var pool = try Pool.init(&.{try Io.net.IpAddress.parseLiteral("10.0.0.1:6881")}, 0);
    const remote = try Io.net.IpAddress.parseLiteral("10.0.0.2:50123");
    const admitted = try pool.admit_incoming(remote);
    try std.testing.expectEqual(@as(u8, 1), admitted.index);
    try std.testing.expect(!admitted.recycled);
    try std.testing.expectEqual(Status.active, pool.records[1].status);
    try std.testing.expectError(error.DuplicateConnection, pool.admit_incoming(remote));
    pool.finish(admitted.index);
    try std.testing.expectEqual(Status.dropped, pool.records[1].status);
    try pool.restart();
    pool.reset_epoch();
    try std.testing.expectEqual(Status.dropped, pool.records[1].status);
    try std.testing.expectEqual(@as(u8, 0), pool.next().?.index);
    try std.testing.expectEqual(@as(?Entry, null), pool.next());
    const again = try pool.admit_incoming(remote);
    _ = try pool.ban(again.index);
    var other = remote;
    other.setPort(50124);
    try std.testing.expectError(error.IpAddressBanned, pool.admit_incoming(other));
    try std.testing.expect(pool.banned_ip(other));
}

test "incoming candidates: a learned listen port makes the peer dialable after it leaves" {
    var pool: Pool = .{};
    const remote = try Io.net.IpAddress.parseLiteral("10.0.0.3:50000");
    const admitted = try pool.admit_incoming(remote);
    const listening = (try pool.learn_listen_port(admitted.index, 6881)).?;
    try std.testing.expectEqual(@as(u16, 6881), listening.getPort());
    try std.testing.expect(!pool.records[admitted.index].incoming);
    pool.finish(admitted.index);
    pool.reset_epoch();
    try std.testing.expectEqual(admitted.index, pool.next().?.index);
    try std.testing.expectEqual(@as(?Io.net.IpAddress, null), try pool.learn_listen_port(0, 6882));
}

test "incoming candidates: a saturated pool recycles retired incoming records first by IP" {
    var pool: Pool = .{};
    for (0..peers_max) |index| {
        var address = try Io.net.IpAddress.parseLiteral("10.1.0.1:40000");
        address.ip4.bytes[3] = @intCast(index % 200 + 1);
        address.setPort(@intCast(40000 + index));
        const admitted = try pool.admit_incoming(address);
        pool.finish(admitted.index);
    }
    var repeat = try Io.net.IpAddress.parseLiteral("10.1.0.6:41000");
    const recycled = try pool.admit_incoming(repeat);
    try std.testing.expect(recycled.recycled);
    try std.testing.expectEqual(@as(u8, 5), recycled.index);
    repeat.setPort(41001);
    const fallback = try pool.admit_incoming(repeat);
    try std.testing.expect(fallback.recycled);
    try std.testing.expect(fallback.index != recycled.index);
    for (pool.records[0..pool.len]) |*record| record.status = .active;
    repeat.setPort(41002);
    try std.testing.expectError(error.TooManyPeers, pool.admit_incoming(repeat));
}

test "PEX candidates: initial rotation deduplicates endpoints and keeps stable indices" {
    const a: Io.net.IpAddress = .{ .ip4 = .loopback(1) };
    const b: Io.net.IpAddress = .{ .ip4 = .loopback(2) };
    var pool = try Pool.init(&.{ a, a, b }, 1);
    try std.testing.expectEqual(@as(u8, 2), pool.len);
    const first = pool.next().?;
    const second = pool.next().?;
    try std.testing.expectEqual(@as(u8, 0), first.index);
    try std.testing.expect(first.address.eql(&a));
    try std.testing.expectEqual(@as(u8, 1), second.index);
    try std.testing.expect(second.address.eql(&b));
    pool.finish(first.index);
    pool.finish(second.index);
    try std.testing.expect(pool.next() == null);
    try std.testing.expectEqual(@as(u8, 2), pool.len);
    try std.testing.expectError(error.InvalidPeerIndex, Pool.init(&.{a}, 1));
    try std.testing.expectError(error.InvalidPeerIndex, Pool.init(&.{}, 1));
    var empty = try Pool.init(&.{}, 0);
    try std.testing.expect(empty.next() == null);
    const oversized: [peers_max + 1]Io.net.IpAddress = @splat(a);
    try std.testing.expectError(error.TooManyPeers, Pool.init(&oversized, 0));
}

test "PEX candidates: duplicate IP ports and initial endpoints never consume more quota" {
    const bootstrap: Io.net.IpAddress = .{ .ip4 = .loopback(1) };
    var pool = try Pool.init(&.{bootstrap}, 0);
    const source = pool.next().?;
    var bytes: [12]u8 = undefined;
    const addresses = test_contacts(&bytes, 1, 2, 6881);
    var message = test_message(addresses, &.{});
    const flags = [_]u8{ 0xff, 2 };
    message.added[0].flags = &flags;
    try std.testing.expect(try pool.apply(source.index, message));
    try std.testing.expectEqual(@as(u8, 2), pool.records[0].source_count);
    try std.testing.expectEqual(@as(u8, 0xff), pool.records[1].flags);
    _ = test_contacts(&bytes, 1, 2, 6882);
    try std.testing.expect(!try pool.apply(source.index, message));
    try std.testing.expectEqual(@as(u8, 3), pool.len);
    const duplicate_bootstrap = [_]u8{ 127, 0, 0, 1, 0, 1 };
    try std.testing.expect(!try pool.apply(source.index, test_message(&duplicate_bootstrap, &.{})));
    try std.testing.expectEqual(@as(u8, 2), pool.pex_len);
}

test "peer list: records_limit bounds peers learned from PEX and direct sources" {
    const bootstrap: Io.net.IpAddress = .{ .ip4 = .loopback(1) };
    var pool = try Pool.init(&.{bootstrap}, 0);
    pool.records_limit = 2;
    const source = pool.next().?;
    var bytes: [12]u8 = undefined;
    const addresses = test_contacts(&bytes, 1, 2, 6881);
    try std.testing.expect(try pool.apply(source.index, test_message(addresses, &.{})));
    try std.testing.expectEqual(@as(u8, 2), pool.len);
    try pool.retry_direct(.{ .ip4 = .loopback(7000) });
    try std.testing.expectEqual(@as(u8, 2), pool.len);
    try pool.retry_direct(bootstrap);
    try std.testing.expectEqual(@as(u8, 2), pool.len);
    var sourced = try Pool.init(&.{bootstrap}, 0);
    sourced.source_limit = 1;
    const announcer = sourced.next().?;
    var many: [12]u8 = undefined;
    const contacts = test_contacts(&many, 2, 2, 6881);
    _ = try sourced.apply(announcer.index, test_message(contacts, &.{}));
    try std.testing.expectEqual(@as(u8, 1), sourced.records[announcer.index].source_count);
}

test "PEX candidates: drops only retire queued peers owned by their announcing source" {
    var pool = try Pool.init(&.{ .{ .ip4 = .loopback(1) }, .{ .ip4 = .loopback(2) } }, 0);
    const a = pool.next().?;
    const b = pool.next().?;
    var bytes: [12]u8 = undefined;
    const addresses = test_contacts(&bytes, 1, 2, 6881);
    try std.testing.expect(try pool.apply(a.index, test_message(addresses, &.{})));
    try std.testing.expect(!try pool.apply(b.index, test_message(&.{}, addresses)));
    try std.testing.expectEqual(Status.queued, pool.records[2].status);
    const active = pool.next().?;
    try std.testing.expect(!try pool.apply(a.index, test_message(&.{}, addresses)));
    try std.testing.expectEqual(Status.active, pool.records[active.index].status);
    try std.testing.expectEqual(Status.dropped, pool.records[3].status);
    try std.testing.expect(!try pool.apply(a.index, test_message(addresses, &.{})));
    pool.finish(active.index);
    try std.testing.expect(pool.next() == null);
    try std.testing.expectEqual(@as(u8, 4), pool.len);
}

test "PEX candidates: per-source saturation rolls back additions and drops atomically" {
    var pool = try Pool.init(&.{.{ .ip4 = .loopback(1) }}, 0);
    const source = pool.next().?;
    var initial: [source_peers_max * 6]u8 = undefined;
    const initial_contacts = test_contacts(&initial, 1, source_peers_max, 6881);
    _ = try pool.apply(source.index, test_message(initial_contacts, &.{}));
    const before = pool;
    var extra: [6]u8 = undefined;
    const added = test_contacts(&extra, 200, 1, 6881);
    try std.testing.expectError(
        error.PexSourceCapacityExceeded,
        pool.apply(source.index, test_message(added, initial_contacts[0..6])),
    );
    try expect_pool_equal(&before, &pool);
    try std.testing.expectEqual(@as(u8, source_peers_max), pool.records[0].source_count);
    try std.testing.expectError(error.InvalidPeerIndex, pool.apply(127, .{}));
    try std.testing.expectError(error.PexInvalidContacts, pool.apply(0, test_message("x", &.{})));
    try expect_pool_equal(&before, &pool);
}

test "PEX candidates: global lifetime and pool saturation drop contacts without failing" {
    const sources_full = pex_peers_max / source_peers_max;
    var initial: [peers_max - pex_peers_max + 1]Io.net.IpAddress = undefined;
    for (&initial, 0..) |*address, index| address.* = .{ .ip4 = .loopback(@intCast(index + 1)) };
    var pool = try Pool.init(initial[0 .. sources_full + 1], 0);
    var source: [sources_full + 1]Entry = undefined;
    for (&source) |*entry| entry.* = pool.next().?;
    var bytes: [source_peers_max * 6]u8 = undefined;
    for (0..sources_full) |index| {
        const first: u8 = @intCast(1 + index * source_peers_max);
        _ = try pool.apply(source[index].index, test_message(
            test_contacts(&bytes, first, source_peers_max, 1),
            &.{},
        ));
    }
    try std.testing.expectEqual(@as(u8, pex_peers_max), pool.pex_len);
    const before = pool;
    var late_bytes: [6]u8 = undefined;
    const late = test_message(test_contacts(&late_bytes, 250, 1, 1), &.{});
    try std.testing.expect(pool.saturated());
    try std.testing.expect(!try pool.apply(source[sources_full].index, late));
    try expect_pool_equal(&before, &pool);
    var full = try Pool.init(&initial, 0);
    const owners: [2]Entry = .{ full.next().?, full.next().? };
    const remaining = peers_max - initial.len;
    _ = try full.apply(owners[0].index, test_message(
        test_contacts(&bytes, 1, source_peers_max, 1),
        &.{},
    ));
    _ = try full.apply(owners[1].index, test_message(
        test_contacts(&bytes, 1 + source_peers_max, remaining - source_peers_max, 1),
        &.{},
    ));
    try std.testing.expectEqual(@as(u8, peers_max), full.len);
    const full_before = full;
    try std.testing.expect(!try full.apply(owners[1].index, late));
    try expect_pool_equal(&full_before, &full);
    var mixed_bytes: [12]u8 = undefined;
    const known = test_contacts(&mixed_bytes, 1, 1, 1);
    const fresh = test_contacts(mixed_bytes[6..], 251, 1, 1);
    try std.testing.expect(!try full.apply(owners[0].index, test_message(fresh, known)));
    try std.testing.expectEqual(Status.dropped, full.records[initial.len].status);
    try std.testing.expectEqual(@as(u8, peers_max), full.len);
}

test "PEX candidates: IPv6 duplicate IP admission ignores alternate ports" {
    var pool = try Pool.init(&.{.{ .ip4 = .loopback(1) }}, 0);
    const source = pool.next().?;
    var bytes: [18]u8 = @splat(0);
    bytes[0] = 0x20;
    bytes[1] = 0x01;
    bytes[15] = 1;
    std.mem.writeInt(u16, bytes[16..18], 6881, .big);
    const message = pex.Message{ .added = .{ .{}, .{ .bytes = &bytes, .ipv6 = true } } };
    try std.testing.expect(try pool.apply(source.index, message));
    std.mem.writeInt(u16, bytes[16..18], 6882, .big);
    try std.testing.expect(!try pool.apply(source.index, message));
    try std.testing.expectEqual(@as(u8, 1), pool.pex_len);
}

test "PEX candidates: seeded state fuzz keeps finite lifetime and source ownership" {
    try std.testing.fuzz({}, fuzz_pool, .{});
}

fn fuzz_pool(_: void, smith: *std.testing.Smith) !void {
    var pool = try Pool.init(&.{ .{ .ip4 = .loopback(1) }, .{ .ip4 = .loopback(2) } }, 0);
    const first = pool.next().?;
    const second = pool.next().?;
    var bytes: [24]u8 = undefined;
    var completed: usize = 0;
    for (0..128) |_| {
        const source = if (smith.value(bool)) first else second;
        const contacts = test_contacts(&bytes, @intCast(1 + smith.index(100)), smith.index(5), 1);
        const drop = smith.value(bool);
        const message = if (drop) test_message(&.{}, contacts) else test_message(contacts, &.{});
        const before = pool;
        _ = pool.apply(source.index, message) catch |err| {
            try std.testing.expect(err == error.PexSourceCapacityExceeded or
                err == error.TooManyPexPeers);
            try expect_pool_equal(&before, &pool);
            continue;
        };
        if (smith.value(bool)) {
            if (pool.next()) |entry| {
                pool.finish(entry.index);
                completed += 1;
            }
        }
        try std.testing.expect(pool.len <= peers_max);
        try std.testing.expect(pool.pex_len <= 2 * source_peers_max);
        try std.testing.expect(completed <= 2 * source_peers_max);
        try std.testing.expectEqual(@as(usize, pool.len), pool.pex_len + @as(usize, 2));
        for (pool.records[2..pool.len]) |record| {
            try std.testing.expect(record.source == first.index or record.source == second.index);
        }
    }
}

fn test_peer_message(address: Io.net.IpAddress, bytes: *[18]u8) pex.Message {
    switch (address) {
        .ip4 => |value| {
            @memcpy(bytes[0..4], &value.bytes);
            std.mem.writeInt(u16, bytes[4..6], value.port, .big);
            return test_message(bytes[0..6], &.{});
        },
        .ip6 => |value| {
            @memcpy(bytes[0..16], &value.bytes);
            std.mem.writeInt(u16, bytes[16..18], value.port, .big);
            return .{ .added = .{ .{}, .{ .bytes = bytes, .ipv6 = true } } };
        },
    }
}

test "PEX candidates: public sources cannot introduce local targets across either family" {
    const source_texts = [_][]const u8{
        "8.8.8.8:6881",
        "[2606:4700::1111]:6881",
        "[::1:0:0:0:1]:6881",
    };
    const target_texts = [_][]const u8{
        "10.0.0.1:6881",    "172.16.0.1:6881",  "172.31.255.254:6881",
        "192.168.0.1:6881", "127.0.0.1:6881",   "169.254.1.1:6881",
        "100.64.0.1:6881",  "100.127.0.1:6881", "[::1]:6881",
        "[fc00::1]:6881",   "[fdff::1]:6881",   "[fe80::1]:6881",
        "[febf::1]:6881",   "[fec0::1]:6881",   "[feff::1]:6881",
    };
    var bytes: [18]u8 = undefined;
    for (source_texts) |source_text| {
        const source_address = try Io.net.IpAddress.parseLiteral(source_text);
        var pool = try Pool.init(&.{source_address}, 0);
        const source = pool.next().?;
        const before = pool;
        for (target_texts) |target_text| {
            const target = try Io.net.IpAddress.parseLiteral(target_text);
            try std.testing.expectError(
                error.PexForbiddenAddress,
                pool.apply(source.index, test_peer_message(target, &bytes)),
            );
            try expect_pool_equal(&before, &pool);
        }
    }
}

test "PEX candidates: local sources retain LAN discovery and public targets remain admitted" {
    const sources = [_][]const u8{
        "127.0.0.1:6881", "10.0.0.1:6881", "[::1]:6881", "[fc00::1]:6881",
    };
    const targets = [_][]const u8{
        "192.168.1.1:6881", "[fe80::1]:6881", "8.8.8.8:6881", "[2606:4700::1111]:6881",
    };
    var bytes: [18]u8 = undefined;
    for (sources) |source_text| {
        const source_address = try Io.net.IpAddress.parseLiteral(source_text);
        var pool = try Pool.init(&.{source_address}, 0);
        const source = pool.next().?;
        for (targets) |target_text| {
            const target = try Io.net.IpAddress.parseLiteral(target_text);
            try std.testing.expect(try pool.apply(source.index, test_peer_message(target, &bytes)));
        }
        try std.testing.expectEqual(@as(u8, 4), pool.pex_len);
    }
    const public_source = try Io.net.IpAddress.parseLiteral("8.8.4.4:6881");
    const public_target = try Io.net.IpAddress.parseLiteral("[2606:4700::1111]:6881");
    var pool = try Pool.init(&.{public_source}, 0);
    const source = pool.next().?;
    try std.testing.expect(try pool.apply(source.index, test_peer_message(public_target, &bytes)));
}

test "PEX candidates: forbidden address rolls back a full batch without deleting trusted peers" {
    const source_address = try Io.net.IpAddress.parseLiteral("8.8.8.8:6881");
    const trusted = try Io.net.IpAddress.parseLiteral("127.0.0.1:6881");
    var pool = try Pool.init(&.{ source_address, trusted }, 0);
    const source = pool.next().?;
    const bytes = [_]u8{
        1,  1, 1, 1, 0x1a, 0xe1,
        10, 0, 0, 1, 0x1a, 0xe1,
    };
    const before = pool;
    try std.testing.expectError(
        error.PexForbiddenAddress,
        pool.apply(source.index, test_message(&bytes, &.{})),
    );
    try expect_pool_equal(&before, &pool);
    var trusted_bytes: [18]u8 = undefined;
    try std.testing.expect(!try pool.apply(
        source.index,
        test_peer_message(trusted, &trusted_bytes),
    ));
    try expect_pool_equal(&before, &pool);
}

test "PEX candidates: local network prefix boundaries do not classify adjacent public ranges" {
    const public_addresses = [_][]const u8{
        "172.15.255.254:1",  "172.32.0.1:1",  "192.167.255.254:1", "192.169.0.1:1",
        "169.253.255.254:1", "169.255.0.1:1", "100.63.255.254:1",  "100.128.0.1:1",
        "[fbff::1]:1",       "[fe00::1]:1",   "[fe7f::1]:1",       "[::1:0:0:0:1]:1",
    };
    for (public_addresses) |text| {
        try std.testing.expect(!local_address(try Io.net.IpAddress.parseLiteral(text)));
    }
}

test "PEX candidates: direct discovery and joined epochs preserve endpoint and source indices" {
    const first = try Io.net.IpAddress.parseLiteral("127.0.0.1:1234");
    const second = try Io.net.IpAddress.parseLiteral("127.0.0.1:1235");
    var pool = try Pool.init(&.{first}, 0);
    const active = pool.next().?;
    const before = pool;
    try std.testing.expectError(error.InvalidPeerIndex, pool.restart());
    try expect_pool_equal(&before, &pool);
    try std.testing.expectError(error.InvalidPeerIndex, pool.activate(active.index));
    pool.finish(active.index);
    try pool.restart();
    const retained = pool.next().?;
    try std.testing.expectEqual(active.index, retained.index);
    try std.testing.expectEqual(@as(u8, 0), try pool.admit_direct(first));
    try std.testing.expectEqual(@as(u8, 1), try pool.admit_direct(second));
    pool.finish(retained.index);
    try pool.activate(1);
    pool.finish(1);
    try std.testing.expectEqual(@as(u8, 2), pool.len);
    try std.testing.expectEqual(@as(u8, 0), pool.pex_len);
    try std.testing.expectError(error.InvalidPort, pool.admit_direct(.{ .ip4 = .loopback(0) }));
    try std.testing.expectEqual(@as(u8, 2), pool.len);
}

test "PEX candidates: direct promotion protects dropped entries without retrying completed peers" {
    for ([_]bool{ false, true }) |completed| {
        const owner_address: Io.net.IpAddress = .{ .ip4 = .loopback(1234) };
        const target: Io.net.IpAddress = .{ .ip4 = .loopback(1235) };
        var pool = try Pool.init(&.{owner_address}, 0);
        const owner = pool.next().?;
        var bytes: [18]u8 = undefined;
        var announcement = test_peer_message(target, &bytes);
        announcement.added[0].flags = &.{0x04};
        _ = try pool.apply(owner.index, announcement);
        if (completed) {
            const active = pool.next().?;
            pool.finish(active.index);
        } else {
            _ = try pool.apply(owner.index, test_message(&.{}, bytes[0..6]));
        }
        try std.testing.expectEqual(@as(u8, 1), try pool.admit_direct(target));
        try std.testing.expect(pool.records[1].source == null);
        try std.testing.expectEqual(@as(u8, 0), pool.records[1].flags);
        const expected_status: Status = if (completed) .done else .queued;
        try std.testing.expectEqual(expected_status, pool.records[1].status);
        _ = try pool.apply(owner.index, test_message(&.{}, bytes[0..6]));
        try std.testing.expectEqual(expected_status, pool.records[1].status);
        try std.testing.expectEqual(@as(u8, 1), pool.pex_len);
        try std.testing.expectEqual(@as(u8, 1), pool.records[owner.index].source_count);
        if (!completed) {
            const active = pool.next().?;
            pool.finish(active.index);
        }
        try std.testing.expect(pool.next() == null);
        pool.finish(owner.index);
    }
}

test "PEX candidates: direct promotions never refund a source lifetime quota" {
    var pool = try Pool.init(&.{.{ .ip4 = .loopback(1234) }}, 0);
    const owner = pool.next().?;
    var bytes: [source_peers_max * 6]u8 = undefined;
    const contacts = test_contacts(&bytes, 1, source_peers_max, 5000);
    const message = test_message(contacts, &.{});
    _ = try pool.apply(owner.index, message);
    for (0..source_peers_max) |index| {
        const peer = try message.added[0].get(index);
        const promoted = try pool.admit_direct(peer.address);
        try std.testing.expectEqual(@as(u8, @intCast(index + 1)), promoted);
    }
    try std.testing.expectEqual(@as(u8, source_peers_max), pool.pex_len);
    try std.testing.expectEqual(@as(u8, source_peers_max), pool.records[owner.index].source_count);
    var extra: [6]u8 = undefined;
    const next = test_contacts(&extra, 99, 1, 5000);
    const before = pool;
    const saturated = pool.apply(owner.index, test_message(next, &.{}));
    try std.testing.expectError(error.PexSourceCapacityExceeded, saturated);
    try expect_pool_equal(&before, &pool);
}

test "PEX candidates: direct promotions preserve global lifetime and total capacity bounds" {
    const addresses = [_]Io.net.IpAddress{
        .{ .ip4 = .loopback(1234) }, .{ .ip4 = .loopback(1235) },
    };
    var pool = try Pool.init(&addresses, 0);
    var owners: [addresses.len]Entry = undefined;
    for (&owners) |*owner| owner.* = pool.next().?;
    for (owners, 0..) |owner, source_index| {
        var bytes: [source_peers_max * 6]u8 = undefined;
        const first: u8 = @intCast(source_index * source_peers_max + 1);
        const contacts = test_contacts(&bytes, first, source_peers_max, 5000);
        const message = test_message(contacts, &.{});
        _ = try pool.apply(owner.index, message);
        for (0..source_peers_max) |index| {
            const peer = try message.added[0].get(index);
            _ = try pool.admit_direct(peer.address);
        }
        const count = pool.records[owner.index].source_count;
        try std.testing.expectEqual(@as(u8, source_peers_max), count);
    }
    try std.testing.expectEqual(@as(u8, pex_peers_max), pool.pex_len);
    var extra: [6]u8 = undefined;
    const next = test_contacts(&extra, 250, 1, 5000);
    const before = pool;
    try std.testing.expect(!try pool.apply(owners[0].index, test_message(next, &.{})));
    try expect_pool_equal(&before, &pool);
    while (pool.len < peers_max) {
        _ = try pool.admit_direct(.{ .ip4 = .loopback(40000 + @as(u16, pool.len)) });
    }
    const full = pool;
    const exhausted = pool.admit_direct(.{ .ip4 = .loopback(60000) });
    try std.testing.expectError(error.TooManyPeers, exhausted);
    try expect_pool_equal(&full, &pool);
    try std.testing.expectEqual(@as(u8, pex_peers_max), pool.pex_len);
}

test "peer candidates: retried discovery peers beyond a full pool are dropped" {
    var pool = try Pool.init(&.{}, 0);
    while (pool.len < peers_max) {
        _ = try pool.admit_direct(.{ .ip4 = .loopback(40000 + @as(u16, pool.len)) });
    }
    const full = pool;
    try pool.retry_direct(.{ .ip4 = .loopback(60000) });
    try expect_pool_equal(&full, &pool);
    const first = pool.next().?;
    pool.finish(first.index);
    try pool.retry_direct(pool.records[first.index].address);
    try std.testing.expectEqual(Status.queued, pool.records[first.index].status);
}

test "peer candidates: a recycled slot gets a new key so a stale contributor never resolves" {
    var pool: Pool = .{};
    const retired = try pool.admit_incoming(.{ .ip4 = .loopback(30000) });
    const stale = pool.peer_key(retired.index);
    try std.testing.expectEqual(@as(?u8, retired.index), pool.key_index(stale));
    pool.finish(retired.index);
    while (pool.len < peers_max) {
        _ = try pool.admit_direct(.{ .ip4 = .loopback(40000 + @as(u16, pool.len)) });
    }
    const recycled = try pool.admit_incoming(.{ .ip4 = .loopback(30001) });
    try std.testing.expect(recycled.recycled);
    try std.testing.expectEqual(retired.index, recycled.index);
    try std.testing.expectEqual(@as(?u8, null), pool.key_index(stale));
    const fresh = pool.peer_key(recycled.index);
    try std.testing.expect(fresh != stale);
    try std.testing.expectEqual(@as(?u8, recycled.index), pool.key_index(fresh));
    try std.testing.expectEqual(@as(?u8, null), (Pool{}).key_index(fresh));
}

test "peer candidates: explicit retries preserve active owners and requeue finished peers" {
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(1234) };
    var pool = try Pool.init(&.{address}, 0);
    const first = pool.next().?;
    try pool.retry_direct(address);
    try std.testing.expectEqual(Status.active, pool.records[first.index].status);
    pool.finish(first.index);
    try std.testing.expectEqual(Status.done, pool.records[first.index].status);
    try pool.retry_direct(address);
    try std.testing.expectEqual(Status.queued, pool.records[first.index].status);
    try std.testing.expectEqual(first.index, pool.next().?.index);
    try std.testing.expectEqual(@as(u8, 1), pool.len);
}

test "PEX candidates: pending alternatives deduplicate direct contacts and preserve pool state" {
    const a: Io.net.IpAddress = .{ .ip4 = .loopback(1) };
    const b: Io.net.IpAddress = .{ .ip4 = .loopback(2) };
    const c: Io.net.IpAddress = .{ .ip6 = .loopback(3) };
    const d: Io.net.IpAddress = .{ .ip6 = .loopback(4) };
    var pool = try Pool.init(&.{ a, b, c }, 0);
    _ = pool.next().?;
    const finished = pool.next().?;
    pool.finish(finished.index);
    const original = pool;
    try std.testing.expectEqual(@as(usize, 1), try pool.pending_count(.{}));
    try std.testing.expectEqual(@as(usize, 2), try pool.pending_count(.{
        .direct = &.{ a, b, c, d, d },
    }));
    try expect_pool_equal(&original, &pool);
    pool.records[2].source = 0;
    pool.records[2].flags = 0;
    try std.testing.expectEqual(@as(usize, 0), try pool.pending_count(.{ .utp_only = true }));
    try std.testing.expectEqual(@as(usize, 2), try pool.pending_count(.{
        .direct = &.{ c, c, d, d },
        .utp_only = true,
    }));
    for ([_]Status{ .transport_skipped, .dropped }) |status| {
        pool.records[2].status = status;
        try std.testing.expectEqual(@as(usize, 1), try pool.pending_count(.{ .direct = &.{c} }));
    }
    pool.records[2].status = .done;
    try std.testing.expectEqual(@as(usize, 0), try pool.pending_count(.{ .direct = &.{c} }));
    const oversized: [peers_max + 1]Io.net.IpAddress = @splat(a);
    try std.testing.expectError(error.TooManyPeers, pool.pending_count(.{ .direct = &oversized }));
}

test "peer candidates: BEP 40 priority orders queued peers and keeps indices stable" {
    const local = try Io.net.IpAddress.parseLiteral("123.213.32.10:6881");
    const addresses = [_]Io.net.IpAddress{
        try Io.net.IpAddress.parseLiteral("98.76.54.32:1"),
        try Io.net.IpAddress.parseLiteral("123.213.32.234:2"),
        try Io.net.IpAddress.parseLiteral("[2001:db8::1]:3"),
        try Io.net.IpAddress.parseLiteral("45.67.89.10:4"),
    };
    var pool = try Pool.init(&addresses, 0);
    try std.testing.expectEqual(@as(u8, 0), pool.peek().?.index);
    pool.prioritize(local);
    var previous: ?u32 = null;
    for (0..3) |_| {
        const entry = pool.next().?;
        try std.testing.expect(entry.address.eql(&addresses[entry.index]));
        const value = try peer_priority.priority(local, entry.address);
        if (previous) |last| try std.testing.expect(value <= last);
        previous = value;
    }
    try std.testing.expectEqual(@as(u8, 2), pool.next().?.index);
    try std.testing.expect(pool.next() == null);
}

test "peer candidates: banned peers are never revived by retries or epochs" {
    const a: Io.net.IpAddress = .{ .ip4 = .loopback(1) };
    const b: Io.net.IpAddress = .{ .ip4 = .loopback(2) };
    var pool = try Pool.init(&.{ a, b }, 0);
    const first = pool.next().?;
    const banned = try pool.ban(first.index);
    try std.testing.expect(banned.eql(&a));
    pool.finish(first.index);
    try std.testing.expectEqual(Status.banned, pool.records[first.index].status);
    try pool.retry_direct(a);
    try std.testing.expectEqual(first.index, try pool.admit_direct(a));
    try pool.restart();
    try std.testing.expectEqual(@as(usize, 1), try pool.pending_count(.{ .direct = &.{a} }));
    try std.testing.expect(pool.next().?.address.eql(&b));
    try std.testing.expect(pool.next() == null);
    try std.testing.expectError(error.InvalidPeerIndex, pool.ban(9));
}

test "peer candidates: BEP 40 eviction replaces only the lowest lower-priority peer" {
    const local = try Io.net.IpAddress.parseLiteral("123.213.32.10:6881");
    const near = try Io.net.IpAddress.parseLiteral("123.213.32.234:2");
    const far = try Io.net.IpAddress.parseLiteral("98.76.54.32:1");
    const v6 = try Io.net.IpAddress.parseLiteral("[2001:db8::1]:3");
    const near_value = try peer_priority.priority(local, near);
    const far_value = try peer_priority.priority(local, far);
    const high = if (near_value > far_value) near else far;
    const low = if (near_value > far_value) far else near;
    const connected = [_]?Io.net.IpAddress{ null, high, v6, low };
    try std.testing.expectEqual(@as(?usize, 3), eviction_target(local, &connected, high));
    try std.testing.expect(eviction_target(local, &connected, low) == null);
    try std.testing.expect(eviction_target(local, &.{ null, v6 }, high) == null);
}

test "peer candidates: extension handshake yourip yields the BEP 40 local address" {
    var nodes: [16]bencode.Node = undefined;
    const ipv4 = external_address("d6:yourip4:\x0a\x00\x00\x07e", &nodes).?;
    try std.testing.expectEqualSlices(u8, &.{ 10, 0, 0, 7 }, &ipv4.ip4.bytes);
    const payload_v6 = "d6:yourip16:\x20\x01\x00\x00\x00\x00\x00\x00" ++
        "\x00\x00\x00\x00\x00\x00\x00\x01e";
    const ipv6 = external_address(payload_v6, &nodes).?;
    try std.testing.expectEqual(@as(u8, 0x20), ipv6.ip6.bytes[0]);
    try std.testing.expect(external_address("d6:yourip3:abce", &nodes) == null);
    try std.testing.expect(external_address("d6:youripi4ee", &nodes) == null);
    try std.testing.expect(external_address("garbage", &nodes) == null);
}

test "peer candidates: the torrent ban table refuses tracker, PEX and incoming peers" {
    const io = testing_io;
    var ban_records: resume_controls.BanRecords = .{};
    var bans: resume_controls.Bans = .{ .records = &ban_records };
    const tracker: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 10, 0, 0, 7 }, .port = 6881 } };
    const source: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 10, 0, 0, 1 }, .port = 6881 } };
    var pool = try Pool.init(&.{ tracker, source }, 0);
    pool.bans = &bans;
    _ = try bans.ban(io, .{ .ip4 = .{ .bytes = .{ 10, 0, 0, 7 }, .port = 1 } });
    try std.testing.expectEqual(@as(usize, 1), try pool.pending_count(.{}));
    const first = pool.next().?;
    try std.testing.expect(first.address.eql(&source));
    try std.testing.expectEqual(Status.banned, pool.records[0].status);
    try std.testing.expectError(error.PeerBanned, pool.activate(0));
    var added: [12]u8 = undefined;
    const contacts = test_contacts(&added, 8, 2, 7000);
    _ = try bans.ban(io, .{ .ip4 = .{ .bytes = .{ 10, 0, 0, 9 }, .port = 1 } });
    _ = try pool.apply(first.index, test_message(contacts, &.{}));
    try std.testing.expectEqual(@as(u8, 3), pool.len);
    try std.testing.expectEqual(@as([4]u8, .{ 10, 0, 0, 8 }), pool.records[2].address.ip4.bytes);
    const dialed: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 10, 0, 0, 9 }, .port = 9 } };
    const direct = try pool.admit_direct(dialed);
    try std.testing.expectEqual(Status.banned, pool.records[direct].status);
    try pool.retry_direct(dialed);
    try std.testing.expectEqual(Status.banned, pool.records[direct].status);
    try std.testing.expectError(error.IpAddressBanned, pool.admit_incoming(.{ .ip4 = .{
        .bytes = .{ 10, 0, 0, 7 },
        .port = 51000,
    } }));
    var mapped: Io.net.IpAddress = .{ .ip6 = .{ .bytes = @splat(0), .port = 51001 } };
    mapped.ip6.bytes[10] = 0xff;
    mapped.ip6.bytes[11] = 0xff;
    mapped.ip6.bytes[12..16].* = .{ 10, 0, 0, 9 };
    try std.testing.expectError(error.IpAddressBanned, pool.admit_incoming(mapped));
    const next = pool.next().?;
    try std.testing.expectEqual(@as(u8, 2), next.index);
    try std.testing.expect(pool.next() == null);
    _ = try bans.ban(io, .{ .ip4 = .{ .bytes = .{ 10, 0, 0, 1 }, .port = 1 } });
    pool.finish(first.index);
    pool.finish(next.index);
    try pool.restart();
    try std.testing.expectEqual(@as(u8, 2), pool.next().?.index);
    try std.testing.expect(pool.next() == null);
    try std.testing.expectEqual(Status.banned, pool.records[first.index].status);
}

test "peer candidates: loopback endpoints are recognized in both families" {
    try std.testing.expect(loopback(.{ .ip4 = .{ .bytes = .{ 127, 0, 0, 9 }, .port = 1 } }));
    try std.testing.expect(!loopback(.{ .ip4 = .{ .bytes = .{ 10, 0, 0, 1 }, .port = 1 } }));
    var mapped: [16]u8 = @splat(0);
    mapped[10] = 0xff;
    mapped[11] = 0xff;
    mapped[12] = 127;
    try std.testing.expect(loopback(.{ .ip6 = .{ .bytes = mapped, .port = 1 } }));
    var one: [16]u8 = @splat(0);
    one[15] = 1;
    try std.testing.expect(loopback(.{ .ip6 = .{ .bytes = one, .port = 1 } }));
    one[0] = 0xfe;
    try std.testing.expect(!loopback(.{ .ip6 = .{ .bytes = one, .port = 1 } }));
}

test "candidates: max_failcount and min_reconnect_time gate redials of failed peers" {
    const first = try Io.net.IpAddress.parseLiteral("10.0.0.1:6881");
    const second = try Io.net.IpAddress.parseLiteral("10.0.0.2:6881");
    var pool = try Pool.init(&.{ first, second }, 0);
    pool.dial_policy = .{ .failcount_max = 2, .reconnect_ms_min = 1000 };
    const entry = pool.next().?;
    pool.finish(entry.index);
    pool.record_failure(entry.index, 5000);
    pool.reset_epoch();
    pool.clock_ms = 5500;
    try std.testing.expectEqual(@as(u8, 1), pool.next().?.index);
    try std.testing.expectEqual(@as(?Entry, null), pool.next());
    pool.reset_epoch();
    pool.clock_ms = 6000;
    try std.testing.expectEqual(@as(u8, 0), pool.next().?.index);
    pool.finish(0);
    pool.record_failure(0, 6000);
    pool.reset_epoch();
    pool.clock_ms = 1_000_000;
    try std.testing.expectEqual(@as(u8, 1), pool.next().?.index);
    try std.testing.expectEqual(@as(?Entry, null), pool.next());
    pool.dial_policy = null;
    pool.reset_epoch();
    try std.testing.expectEqual(@as(u8, 0), pool.next().?.index);
}

test "candidates: refill keeps fail counters across rounds and reuses exhausted records" {
    const first = try Io.net.IpAddress.parseLiteral("10.0.0.1:6881");
    const second = try Io.net.IpAddress.parseLiteral("10.0.0.2:6881");
    var pool = try Pool.init(&.{first}, 0);
    pool.dial_policy = .{ .failcount_max = 1 };
    pool.finish(pool.next().?.index);
    pool.record_failure(0, 10);
    try pool.refill(&.{ first, second }, 0);
    try std.testing.expectEqual(@as(u8, 2), pool.len);
    try std.testing.expectEqual(@as(u8, 1), pool.records[0].fail_count);
    try std.testing.expectEqual(@as(u8, 1), pool.next().?.index);
    try std.testing.expectEqual(@as(?Entry, null), pool.next());
    var full: Pool = .{ .dial_policy = .{ .failcount_max = 1 } };
    for (0..peers_max) |index| {
        full.records[index] = .{
            .address = .{ .ip4 = .{ .bytes = .{ 10, 1, 0, @intCast(index) }, .port = 1 } },
        };
    }
    full.len = peers_max;
    full.records[7].fail_count = 1;
    try full.refill(&.{second}, 0);
    try std.testing.expect(full.records[7].address.eql(&second));
    try std.testing.expectEqual(@as(u8, 0), full.records[7].fail_count);
}

test "candidates: trim keeps the first records and drops dangling pex sources" {
    var pool: Pool = .{};
    for (0..4) |index| {
        pool.records[index] = .{
            .address = .{ .ip4 = .{ .bytes = .{ 10, 2, 0, @intCast(index) }, .port = 1 } },
        };
    }
    pool.len = 4;
    pool.records[1].source = 0;
    pool.records[2].source = 3;
    pool.records[0].source_count = 1;
    pool.records[3].source_count = 1;
    pool.pex_len = 2;
    pool.trim(3);
    try std.testing.expectEqual(@as(u8, 3), pool.len);
    try std.testing.expectEqual(@as(?u8, null), pool.records[2].source);
    try std.testing.expectEqual(@as(u8, 1), pool.records[0].source_count);
    try std.testing.expectEqual(@as(u8, 1), pool.pex_len);
    pool.trim(10);
    try std.testing.expectEqual(@as(u8, 3), pool.len);
}

test "candidates: no_connect_privileged_ports skips peers below port 1024" {
    const low = try Io.net.IpAddress.parseLiteral("10.0.0.1:80");
    const high = try Io.net.IpAddress.parseLiteral("10.0.0.2:6881");
    var pool = try Pool.init(&.{ low, high }, 0);
    pool.dial_policy = .{ .privileged_ports_blocked = true };
    try std.testing.expectEqual(@as(u8, 1), pool.next().?.index);
    try std.testing.expectEqual(@as(?Entry, null), pool.next());
}

test "candidates: an explicitly added peer clears its fail counter like connect_peer" {
    const address = try Io.net.IpAddress.parseLiteral("10.0.0.9:6881");
    var pool = try Pool.init(&.{address}, 0);
    pool.dial_policy = .{ .failcount_max = 1 };
    pool.finish(pool.next().?.index);
    pool.record_failure(0, 0);
    pool.reset_epoch();
    try std.testing.expectEqual(@as(?Entry, null), pool.next());
    try pool.retry_direct(address);
    try std.testing.expectEqual(@as(u8, 0), pool.next().?.index);
}
