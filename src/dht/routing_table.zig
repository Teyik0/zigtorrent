const std = @import("std");
const message = @import("message.zig");
const identity = @import("identity.zig");
const IpAddress = std.Io.net.IpAddress;

pub const buckets_max = 161;
pub const bucket_nodes_max = 8;
pub const nodes_max = buckets_max * bucket_nodes_max;
pub const good_interval_ms = 15 * std.time.ms_per_min;
pub const fail_count_default: u8 = 2;
pub const Policy = struct {
    fail_count_max: u8 = fail_count_default,
    restrict_ips: bool = true,
    enforce_node_id: bool = true,
    prefer_verified: bool = true,
};
pub const Init = struct { node_id: [20]u8, ipv6: bool, now_ms: u64, policy: Policy = .{} };
pub const Options = struct { contact: message.Contact, now_ms: u64 };
pub const Query = Options;
pub const Nearest = struct { target: [20]u8, now_ms: u64, output: []message.Contact };
pub const Refresh = struct { bucket_index: u16, random: [20]u8 };
pub const Mark = struct { bucket_index: u16, now_ms: u64 };
pub const Admission = union(enum) { added: u16, refreshed: u16, full, probe_required: u16 };
pub const Health = enum { good, questionable, bad };
pub const Node = struct {
    active: bool,
    contact: message.Contact,
    last_response_ms: u64,
    last_query_ms: ?u64 = null,
    failures: u8 = 0,
    bad: bool = false,

    pub fn health(self: *const Node, now_ms: u64) Health {
        if (self.bad) return .bad;
        if (recent(now_ms, self.last_response_ms)) return .good;
        if (self.last_query_ms) |value| {
            if (recent(now_ms, value)) return .good;
        }
        return .questionable;
    }

    fn last_seen(self: *const Node) u64 {
        return @max(self.last_response_ms, self.last_query_ms orelse 0);
    }
};
pub const Bucket = struct {
    prefix: [20]u8,
    depth: u8,
    nodes: [bucket_nodes_max]u16,
    count: u8,
    last_changed_ms: u64,
};

pub const Table = struct {
    node_id: [20]u8,
    ipv6: bool,
    entries: [nodes_max]Node,
    buckets: [buckets_max]Bucket,
    bucket_count: u16,
    node_count: u16,
    entries_used: u16,
    last_now_ms: u64,
    policy: Policy,

    pub fn init(self: *Table, options: Init) void {
        self.policy = options.policy;
        self.node_id = options.node_id;
        self.ipv6 = options.ipv6;
        self.last_now_ms = options.now_ms;
        self.node_count = 0;
        self.entries_used = 0;
        self.bucket_count = 1;
        self.buckets[0] = .{
            .prefix = @splat(0),
            .depth = 0,
            .nodes = undefined,
            .count = 0,
            .last_changed_ms = options.now_ms,
        };
    }

    pub fn admit(self: *Table, options: Options) !Admission {
        try self.check_clock(options.now_ms);
        try self.validate_contact(options.contact);
        if (try self.existing(options.contact)) |index| {
            self.entries[index].last_response_ms = options.now_ms;
            self.entries[index].failures = 0;
            self.entries[index].bad = false;
            self.buckets[try self.bucket_for(options.contact.id)].last_changed_ms = options.now_ms;
            self.last_now_ms = options.now_ms;
            return .{ .refreshed = index };
        }
        if (self.policy.restrict_ips and self.shares_ip(options.contact.address)) return .full;
        for (0..buckets_max) |_| {
            const bucket_index = try self.bucket_for(options.contact.id);
            const bucket = &self.buckets[bucket_index];
            if (bucket.count < bucket_nodes_max) return self.add(bucket_index, options);
            var probe: ?u16 = null;
            for (bucket.nodes[0..bucket.count]) |index| {
                const node = &self.entries[index];
                switch (node.health(options.now_ms)) {
                    .bad => return self.replace(index, bucket_index, options),
                    .questionable => {
                        if (probe == null or node.last_seen() < self.entries[probe.?].last_seen())
                            probe = index;
                    },
                    .good => {},
                }
            }
            self.last_now_ms = options.now_ms;
            if (self.unverified_in(bucket.*, options.contact)) |index|
                return self.replace(index, bucket_index, options);
            if (probe) |index| return .{ .probe_required = index };
            if (!prefix_matches(self.node_id, bucket.prefix, bucket.depth)) return .full;
            if (bucket.depth == 160 or self.bucket_count == buckets_max) return .full;
            self.split(bucket_index, options.now_ms);
        }
        return error.DhtRoutingCapacity;
    }

    pub fn rebase(self: *Table, node_id: [20]u8, now_ms: u64) !u16 {
        try self.check_clock(now_ms);
        const used = self.entries_used;
        self.init(.{
            .node_id = node_id,
            .ipv6 = self.ipv6,
            .now_ms = now_ms,
            .policy = self.policy,
        });
        var kept: u16 = 0;
        for (0..used) |index| {
            const node = self.entries[index];
            if (!node.active or node.bad) continue;
            if (std.mem.eql(u8, &node.contact.id, &node_id)) continue;
            const admission = self.admit(.{ .contact = node.contact, .now_ms = now_ms }) catch
                continue;
            const slot = switch (admission) {
                .added => |value| value,
                .refreshed, .full, .probe_required => continue,
            };
            self.entries[slot].last_response_ms = node.last_response_ms;
            self.entries[slot].last_query_ms = node.last_query_ms;
            self.entries[slot].failures = node.failures;
            kept += 1;
        }
        return kept;
    }

    pub fn used_entries(self: *const Table) []const Node {
        return self.entries[0..self.entries_used];
    }

    pub fn nearest(self: *const Table, options: Nearest) ![]const message.Contact {
        try self.check_clock(options.now_ms);
        const output = options.output[0..@min(options.output.len, bucket_nodes_max)];
        if (overlap(std.mem.asBytes(self), std.mem.sliceAsBytes(output)))
            return error.BufferOverlap;
        var count: usize = 0;
        for (self.used_entries()) |*node| {
            if (!node.active or node.health(options.now_ms) != .good) continue;
            var position: usize = 0;
            while (position < count and
                !closer(node.contact.id, output[position].id, options.target)) position += 1;
            if (position == output.len) continue;
            const end = @min(count, output.len - 1);
            var index = end;
            while (index > position) : (index -= 1) output[index] = output[index - 1];
            output[position] = node.contact;
            count = @min(count + 1, output.len);
        }
        return output[0..count];
    }

    pub fn good_count(self: *const Table, now_ms: u64) !u16 {
        try self.check_clock(now_ms);
        var count: u16 = 0;
        for (self.used_entries()) |*node| {
            if (node.active and node.health(now_ms) == .good) count += 1;
        }
        return count;
    }

    pub fn contact_at(self: *const Table, index: u16) !message.Contact {
        if (index >= self.entries_used or !self.entries[index].active)
            return error.InvalidDhtNodeIndex;
        return self.entries[index].contact;
    }

    pub fn find(self: *const Table, address: IpAddress) !?u16 {
        try message.validate_address(address);
        if ((address == .ip6) != self.ipv6) return error.DhtWrongAddressFamily;
        for (self.used_entries(), 0..) |*node, index| {
            if (node.active and node.contact.address.eql(&address)) return @intCast(index);
        }
        return null;
    }

    pub fn note_failure(self: *Table, index: u16, now_ms: u64) !void {
        try self.check_clock(now_ms);
        _ = try self.contact_at(index);
        const node = &self.entries[index];
        if (node.failures < self.policy.fail_count_max) node.failures += 1;
        node.bad = node.failures >= self.policy.fail_count_max;
        self.last_now_ms = now_ms;
    }

    pub fn observe_query(self: *Table, options: Query) !void {
        try self.check_clock(options.now_ms);
        try self.validate_contact(options.contact);
        const index = try self.existing(options.contact) orelse return error.DhtNodeNotFound;
        self.entries[index].last_query_ms = options.now_ms;
        self.last_now_ms = options.now_ms;
    }

    pub fn remove(self: *Table, contact: message.Contact) !void {
        try self.validate_contact(contact);
        const index = try self.existing(contact) orelse return;
        const bucket = &self.buckets[try self.bucket_for(contact.id)];
        for (bucket.nodes[0..bucket.count], 0..) |stored, position| {
            if (stored != index) continue;
            bucket.count -= 1;
            bucket.nodes[position] = bucket.nodes[bucket.count];
            bucket.last_changed_ms = self.last_now_ms;
            self.entries[index].active = false;
            self.node_count -= 1;
            return;
        }
        return error.InvalidDhtNodeIndex;
    }

    pub fn stale_bucket(self: *const Table, now_ms: u64) !?u16 {
        try self.check_clock(now_ms);
        for (self.buckets[0..self.bucket_count], 0..) |bucket, index| {
            if (now_ms - bucket.last_changed_ms >= good_interval_ms) return @intCast(index);
        }
        return null;
    }

    pub fn refresh_target(self: *const Table, options: Refresh) ![20]u8 {
        if (options.bucket_index >= self.bucket_count) return error.InvalidDhtBucketIndex;
        const bucket = self.buckets[options.bucket_index];
        var result = options.random;
        for (0..bucket.depth) |index| set_bit(&result, index, bit(bucket.prefix, index));
        return result;
    }

    pub fn mark_refreshed(self: *Table, options: Mark) !void {
        try self.check_clock(options.now_ms);
        if (options.bucket_index >= self.bucket_count) return error.InvalidDhtBucketIndex;
        self.buckets[options.bucket_index].last_changed_ms = options.now_ms;
        self.last_now_ms = options.now_ms;
    }

    fn validate_contact(self: *const Table, contact: message.Contact) !void {
        try message.validate_address(contact.address);
        if ((contact.address == .ip6) != self.ipv6) return error.DhtWrongAddressFamily;
        if (self.policy.enforce_node_id)
            try identity.validate(.{ .address = contact.address, .id = contact.id });
        if (std.mem.eql(u8, &contact.id, &self.node_id)) return error.OwnDhtNode;
    }

    fn unverified_in(self: *const Table, bucket: Bucket, contact: message.Contact) ?u16 {
        if (!self.policy.prefer_verified or !verified(contact)) return null;
        for (bucket.nodes[0..bucket.count]) |index| {
            if (!verified(self.entries[index].contact)) return index;
        }
        return null;
    }

    fn shares_ip(self: *const Table, address: IpAddress) bool {
        if (identity.exempt(address)) return false;
        for (self.used_entries()) |*node| {
            if (node.active and same_ip(node.contact.address, address)) return true;
        }
        return false;
    }

    fn existing(self: *const Table, contact: message.Contact) !?u16 {
        for (self.used_entries(), 0..) |*node, index| {
            if (!node.active) continue;
            const same_id = std.mem.eql(u8, &contact.id, &node.contact.id);
            const same_address = node.contact.address.eql(&contact.address);
            if (same_id and same_address) return @intCast(index);
            if (same_id) return error.DhtIdentityConflict;
            if (same_address) return error.DhtAddressConflict;
        }
        return null;
    }

    fn check_clock(self: *const Table, now_ms: u64) !void {
        if (now_ms < self.last_now_ms) return error.DhtClockBackwards;
    }

    fn bucket_for(self: *const Table, id: [20]u8) !u16 {
        for (self.buckets[0..self.bucket_count], 0..) |bucket, index| {
            if (prefix_matches(id, bucket.prefix, bucket.depth)) return @intCast(index);
        }
        return error.InvalidDhtBucketIndex;
    }

    fn add(self: *Table, bucket_index: u16, options: Options) !Admission {
        const index = self.free_index() orelse return error.DhtRoutingCapacity;
        self.assign(index, options);
        const bucket = &self.buckets[bucket_index];
        bucket.nodes[bucket.count] = index;
        bucket.count += 1;
        bucket.last_changed_ms = options.now_ms;
        self.node_count += 1;
        self.last_now_ms = options.now_ms;
        return .{ .added = index };
    }

    fn free_index(self: *Table) ?u16 {
        for (self.used_entries(), 0..) |*node, index| {
            if (!node.active) return @intCast(index);
        }
        if (self.entries_used == nodes_max) return null;
        self.entries_used += 1;
        return self.entries_used - 1;
    }

    fn replace(self: *Table, index: u16, bucket_index: u16, options: Options) Admission {
        self.assign(index, options);
        self.buckets[bucket_index].last_changed_ms = options.now_ms;
        self.last_now_ms = options.now_ms;
        return .{ .added = index };
    }

    fn assign(self: *Table, index: u16, options: Options) void {
        self.entries[index] = .{
            .active = true,
            .contact = options.contact,
            .last_response_ms = options.now_ms,
            .last_query_ms = null,
            .failures = 0,
        };
    }

    fn split(self: *Table, index: u16, now_ms: u64) void {
        const previous = self.buckets[index];
        const next = self.bucket_count;
        self.bucket_count += 1;
        self.buckets[index].depth += 1;
        self.buckets[index].count = 0;
        self.buckets[index].last_changed_ms = now_ms;
        self.buckets[next] = .{
            .prefix = previous.prefix,
            .depth = previous.depth + 1,
            .nodes = undefined,
            .count = 0,
            .last_changed_ms = now_ms,
        };
        set_bit(&self.buckets[next].prefix, previous.depth, 1);
        for (previous.nodes[0..previous.count]) |node_index| {
            const selected = if (bit(self.entries[node_index].contact.id, previous.depth) == 0)
                index
            else
                next;
            const bucket = &self.buckets[selected];
            bucket.nodes[bucket.count] = node_index;
            bucket.count += 1;
        }
    }
};

fn verified(contact: message.Contact) bool {
    identity.validate(.{ .address = contact.address, .id = contact.id }) catch return false;
    return true;
}

fn recent(now_ms: u64, seen_ms: u64) bool {
    return now_ms >= seen_ms and now_ms - seen_ms <= good_interval_ms;
}

fn bit(id: [20]u8, index: usize) u1 {
    return @truncate(id[index / 8] >> @as(u3, @intCast(7 - index % 8)));
}

fn set_bit(id: *[20]u8, index: usize, value: u1) void {
    const mask = @as(u8, 128) >> @as(u3, @intCast(index % 8));
    id[index / 8] = id[index / 8] & ~mask | if (value == 1) mask else @as(u8, 0);
}

fn prefix_matches(id: [20]u8, prefix: [20]u8, depth: u8) bool {
    const bytes = depth / 8;
    if (!std.mem.eql(u8, id[0..bytes], prefix[0..bytes])) return false;
    const remainder = depth % 8;
    if (remainder == 0) return true;
    const mask = @as(u8, 255) << @as(u3, @intCast(8 - remainder));
    return id[bytes] & mask == prefix[bytes] & mask;
}

fn closer(first: [20]u8, second: [20]u8, target: [20]u8) bool {
    for (first, second, target) |left, right, key| {
        const a = left ^ key;
        const b = right ^ key;
        if (a != b) return a < b;
    }
    return false;
}

fn overlap(first: []const u8, second: []const u8) bool {
    if (first.len == 0 or second.len == 0) return false;
    const left = @intFromPtr(first.ptr);
    const right = @intFromPtr(second.ptr);
    return if (left <= right) right - left < first.len else left - right < second.len;
}

fn contact_for(value: u16, far: bool, ipv6: bool) message.Contact {
    var id: [20]u8 = @splat(0);
    std.mem.writeInt(u16, id[18..20], value, .big);
    if (far) id[0] = 128;
    return .{
        .id = id,
        .address = if (ipv6)
            .{ .ip6 = .loopback(1000 + value) }
        else
            .{ .ip4 = .loopback(1000 + value) },
    };
}

fn add_test(table: *Table, contact: message.Contact, now_ms: u64) !u16 {
    return switch (try table.admit(.{
        .contact = contact,
        .now_ms = now_ms,
    })) {
        .added, .refreshed => |index| index,
        else => error.TestUnexpectedResult,
    };
}

fn invariant(table: *const Table) !void {
    var seen: [nodes_max]bool = @splat(false);
    var total: u16 = 0;
    try std.testing.expect(table.bucket_count > 0 and table.bucket_count <= buckets_max);
    for (table.buckets[0..table.bucket_count]) |bucket| {
        try std.testing.expect(bucket.count <= bucket_nodes_max and bucket.depth <= 160);
        for (bucket.nodes[0..bucket.count]) |index| {
            try std.testing.expect(index < table.entries_used and !seen[index]);
            seen[index] = true;
            try std.testing.expect(table.entries[index].active);
            try std.testing.expect(prefix_matches(
                table.entries[index].contact.id,
                bucket.prefix,
                bucket.depth,
            ));
            total += 1;
        }
    }
    for (table.used_entries(), 0..) |*node, index| {
        try std.testing.expectEqual(node.active, seen[index]);
    }
    try std.testing.expectEqual(table.node_count, total);
}

test "DHT routing table: policy restricts one node per public IP and tunes failures" {
    var table: Table = undefined;
    table.init(.{
        .node_id = @splat(0),
        .ipv6 = false,
        .now_ms = 0,
        .policy = .{ .fail_count_max = 3, .enforce_node_id = false },
    });
    var first = contact_for(1, false, false);
    first.address = .{ .ip4 = .{ .bytes = .{ 203, 0, 113, 5 }, .port = 1000 } };
    var second = contact_for(2, false, false);
    second.address = .{ .ip4 = .{ .bytes = .{ 203, 0, 113, 5 }, .port = 2000 } };
    const index = try add_test(&table, first, 0);
    try std.testing.expect((try table.admit(.{ .contact = second, .now_ms = 0 })) == .full);
    try table.note_failure(index, 0);
    try table.note_failure(index, 0);
    try std.testing.expect(table.entries[index].health(0) != .bad);
    try table.note_failure(index, 0);
    try std.testing.expectEqual(Health.bad, table.entries[index].health(0));
    table.policy.restrict_ips = false;
    _ = try add_test(&table, second, 0);
    table.policy.enforce_node_id = true;
    var third = contact_for(3, false, false);
    third.address = .{ .ip4 = .{ .bytes = .{ 198, 51, 100, 9 }, .port = 1000 } };
    if (table.admit(.{ .contact = third, .now_ms = 0 })) |_| {
        return error.TestExpectedError;
    } else |_| {}
}

test "DHT routing table: a single bucket splits iteratively only along our prefix" {
    var table: Table = undefined;
    table.init(.{ .node_id = @splat(0), .ipv6 = false, .now_ms = 0 });
    try std.testing.expectEqual(
        @as(u16, 1),
        table.bucket_count,
    );
    for (1..9) |value| _ = try add_test(&table, contact_for(@intCast(value), false, false), 0);
    try std.testing.expectEqual(
        @as(u16, 1),
        table.bucket_count,
    );
    _ = try add_test(&table, contact_for(9, false, false), 0);
    try std.testing.expectEqual(
        @as(u16, 158),
        table.bucket_count,
    );
    try std.testing.expectEqual(
        @as(u8, 157),
        table.buckets[0].depth,
    );
    try std.testing.expectEqual(
        @as(u16, 9),
        try table.good_count(0),
    );
    try invariant(&table);
}

test "DHT routing table: slots grow on demand and removed slots are reused first" {
    var table: Table = undefined;
    table.init(.{ .node_id = @splat(0), .ipv6 = false, .now_ms = 0 });
    try std.testing.expectEqual(@as(u16, 0), table.entries_used);
    const absent = contact_for(1, true, false).address;
    try std.testing.expectEqual(@as(?u16, null), try table.find(absent));
    try std.testing.expectError(error.InvalidDhtNodeIndex, table.contact_at(0));
    for (1..4) |value| _ = try add_test(&table, contact_for(@intCast(value), true, false), 0);
    try std.testing.expectEqual(@as(u16, 3), table.entries_used);
    try table.remove(contact_for(2, true, false));
    try std.testing.expectEqual(@as(u16, 1), try add_test(&table, contact_for(4, true, false), 0));
    try std.testing.expectEqual(@as(u16, 3), table.entries_used);
    try invariant(&table);
}

test "DHT routing table: non own full buckets probe questionable nodes and replace only bad" {
    var table: Table = undefined;
    table.init(.{ .node_id = @splat(0), .ipv6 = false, .now_ms = 0 });
    for (1..9) |value| _ = try add_test(&table, contact_for(@intCast(value), true, false), 0);
    try std.testing.expect((try table.admit(.{
        .contact = contact_for(9, true, false),
        .now_ms = 0,
    })) == .full);
    try std.testing.expectEqual(
        @as(u16, 2),
        table.bucket_count,
    );
    const now = good_interval_ms + 1;
    const first = try table.admit(.{
        .contact = contact_for(9, true, false),
        .now_ms = now,
    });
    try std.testing.expectEqual(
        @as(u16, 0),
        first.probe_required,
    );
    try table.observe_query(.{
        .contact = contact_for(1, true, false),
        .now_ms = now,
    });
    const second = try table.admit(.{
        .contact = contact_for(9, true, false),
        .now_ms = now,
    });
    try std.testing.expectEqual(
        @as(u16, 1),
        second.probe_required,
    );
    try table.note_failure(1, now);
    try table.note_failure(1, now);
    try std.testing.expectEqual(
        @as(u16, 1),
        try add_test(&table, contact_for(9, true, false), now),
    );
    try std.testing.expectEqual(
        @as(u16, 8),
        table.node_count,
    );
    try std.testing.expectEqual(
        @as(u16, 2),
        try table.good_count(now),
    );
    try std.testing.expectEqualSlices(
        u8,
        &contact_for(9, true, false).id,
        &(try table.contact_at(1)).id,
    );
    try invariant(&table);
}

test "DHT routing table: queries revive questionable nodes but only responses clear failures" {
    var table: Table = undefined;
    table.init(.{ .node_id = @splat(0), .ipv6 = true, .now_ms = 0 });
    const contact = contact_for(1, false, true);
    const index = try add_test(&table, contact, 0);
    try std.testing.expectEqual(
        @as(u16, 1),
        try table.good_count(good_interval_ms),
    );
    const now = good_interval_ms + 1;
    try std.testing.expectEqual(
        @as(u16, 0),
        try table.good_count(now),
    );
    try table.observe_query(.{
        .contact = contact,
        .now_ms = now,
    });
    try std.testing.expectEqual(
        @as(u16, 1),
        try table.good_count(now),
    );
    try table.note_failure(index, now);
    try std.testing.expectEqual(
        @as(u16, 1),
        try table.good_count(now),
    );
    try table.note_failure(index, now);
    try table.observe_query(.{
        .contact = contact,
        .now_ms = now + 1,
    });
    try std.testing.expectEqual(
        @as(u16, 0),
        try table.good_count(now + 1),
    );
    try std.testing.expectEqual(index, try add_test(&table, contact, now + 1));
    try std.testing.expectEqual(
        @as(u16, 1),
        try table.good_count(now + 1),
    );
}

test "DHT routing table: nearest returns at most eight good contacts in exact XOR order" {
    var table: Table = undefined;
    table.init(.{ .node_id = @splat(0), .ipv6 = false, .now_ms = 0 });
    for (1..9) |value| _ = try add_test(&table, contact_for(@intCast(value), false, false), 0);
    var output: [8]message.Contact = undefined;
    var target: [20]u8 = @splat(0);
    target[19] = 7;
    const result = try table.nearest(.{
        .target = target,
        .now_ms = 0,
        .output = &output,
    });
    const expected = [_]u8{ 7, 6, 5, 4, 3, 2, 1, 8 };
    for (result, expected) |contact, value| try std.testing.expectEqual(value, contact.id[19]);
    try table.note_failure(6, 1);
    try table.note_failure(6, 1);
    const limited = try table.nearest(.{
        .target = target,
        .now_ms = 1,
        .output = output[0..3],
    });
    for (limited, [_]u8{ 6, 5, 4 }) |contact, value| {
        try std.testing.expectEqual(value, contact.id[19]);
    }
    const empty = try table.nearest(.{
        .target = target,
        .now_ms = 1,
        .output = output[0..0],
    });
    try std.testing.expectEqual(
        @as(usize, 0),
        empty.len,
    );
    const alias: *[1]message.Contact = @ptrCast(&table.entries[0].contact);
    try std.testing.expectError(
        error.BufferOverlap,
        table.nearest(.{
            .target = target,
            .now_ms = 1,
            .output = alias,
        }),
    );
    try invariant(&table);
}

test "DHT routing table: validation conflicts and explicit removal never replace a live identity" {
    var table: Table = undefined;
    table.init(.{ .node_id = @splat(0), .ipv6 = false, .now_ms = 0 });
    const first = contact_for(1, false, false);
    const index = try add_test(&table, first, 0);
    var changed = first;
    changed.address.setPort(9999);
    try std.testing.expectError(
        error.DhtIdentityConflict,
        add_test(&table, changed, 0),
    );
    changed = first;
    changed.id[19] = 2;
    try std.testing.expectError(
        error.DhtAddressConflict,
        add_test(&table, changed, 0),
    );
    try table.note_failure(index, 0);
    try table.note_failure(index, 0);
    try std.testing.expectError(
        error.DhtAddressConflict,
        add_test(&table, changed, 0),
    );
    try table.remove(first);
    try std.testing.expectEqual(index, try add_test(&table, changed, 0));
    _ = try add_test(&table, contact_for(3, false, false), 0);
    try std.testing.expectEqual(
        @as(u16, 2),
        table.node_count,
    );
    try table.remove(contact_for(4, false, false));
    try std.testing.expectError(
        error.DhtNodeNotFound,
        table.observe_query(.{
            .contact = contact_for(4, false, false),
            .now_ms = 0,
        }),
    );
    changed = first;
    changed.id = @splat(0);
    try std.testing.expectError(
        error.OwnDhtNode,
        add_test(&table, changed, 0),
    );
    try std.testing.expectError(
        error.DhtWrongAddressFamily,
        add_test(&table, contact_for(8, false, true), 0),
    );
    changed = contact_for(9, false, false);
    changed.address.ip4.bytes[0] = 224;
    try std.testing.expectError(
        error.InvalidDhtAddress,
        add_test(&table, changed, 0),
    );
    changed.address = try IpAddress.parseLiteral("124.31.75.21:6881");
    changed.id = identity.create(.{ .address = changed.address, .random = @splat(9) });
    _ = try add_test(&table, changed, 0);
    changed.id[0] ^= 1;
    try std.testing.expectError(
        error.InvalidDhtNodeId,
        add_test(&table, changed, 0),
    );
    try invariant(&table);
}

test "DHT routing table: refresh targets remain inside actual buckets and timestamps stay bounded" {
    var table: Table = undefined;
    table.init(.{ .node_id = @splat(0), .ipv6 = false, .now_ms = 0 });
    for (1..10) |value| _ = try add_test(&table, contact_for(@intCast(value), false, false), 0);
    try std.testing.expectEqual(
        @as(?u16, null),
        try table.stale_bucket(good_interval_ms - 1),
    );
    for (0..table.bucket_count) |_| {
        const index = (try table.stale_bucket(good_interval_ms)) orelse
            return error.TestUnexpectedResult;
        const random: [20]u8 = @splat(0xff);
        const target = try table.refresh_target(.{
            .bucket_index = index,
            .random = random,
        });
        const bucket = table.buckets[index];
        try std.testing.expect(prefix_matches(target, bucket.prefix, bucket.depth));
        for (bucket.depth..160) |position| {
            try std.testing.expectEqual(bit(random, position), bit(target, position));
        }
        try table.mark_refreshed(.{
            .bucket_index = index,
            .now_ms = good_interval_ms,
        });
    }
    try std.testing.expectEqual(
        @as(?u16, null),
        try table.stale_bucket(good_interval_ms),
    );
    try std.testing.expectError(
        error.InvalidDhtBucketIndex,
        table.refresh_target(.{
            .bucket_index = buckets_max,
            .random = @splat(0),
        }),
    );
    try std.testing.expectError(
        error.InvalidDhtBucketIndex,
        table.mark_refreshed(.{
            .bucket_index = buckets_max,
            .now_ms = good_interval_ms,
        }),
    );
    try invariant(&table);
}

test "DHT routing table: backward time and invalid indices never mutate entries near u64 maximum" {
    var table: Table = undefined;
    const now = std.math.maxInt(u64) - 2;
    table.init(.{ .node_id = @splat(0), .ipv6 = false, .now_ms = now });
    const index = try add_test(&table, contact_for(1, false, false), now);
    try std.testing.expectEqual(
        @as(u16, 1),
        try table.good_count(std.math.maxInt(u64)),
    );
    try table.note_failure(index, now + 1);
    try std.testing.expectError(
        error.DhtClockBackwards,
        table.note_failure(index, now),
    );
    try std.testing.expectError(
        error.DhtClockBackwards,
        table.good_count(now),
    );
    try std.testing.expectEqual(
        @as(u8, 1),
        table.entries[index].failures,
    );
    try std.testing.expectError(
        error.InvalidDhtNodeIndex,
        table.note_failure(nodes_max, now + 1),
    );
    try std.testing.expectError(
        error.InvalidDhtNodeIndex,
        table.contact_at(nodes_max),
    );
    try table.mark_refreshed(.{
        .bucket_index = 0,
        .now_ms = std.math.maxInt(u64),
    });
    try std.testing.expectEqual(
        @as(?u16, null),
        try table.stale_bucket(std.math.maxInt(u64)),
    );
    try invariant(&table);
}

fn fill_table(table: *Table) !void {
    table.init(.{ .node_id = @splat(0), .ipv6 = false, .now_ms = 0 });
    var port: u16 = 1000;
    for (0..157) |depth| {
        for (0..bucket_nodes_max) |suffix| {
            var id: [20]u8 = @splat(0);
            set_bit(&id, depth, 1);
            id[19] |= @intCast(suffix);
            _ = try add_test(table, .{ .id = id, .address = .{ .ip4 = .loopback(port) } }, 0);
            port += 1;
        }
    }
    for (1..8) |suffix| {
        var contact = contact_for(@intCast(suffix), false, false);
        contact.address.setPort(port);
        _ = try add_test(table, contact, 0);
        port += 1;
    }
}

test "DHT routing table: every reachable bucket saturates without splitting a non own range" {
    const table = try std.testing.allocator.create(Table);
    defer std.testing.allocator.destroy(table);
    try fill_table(table);
    try std.testing.expectEqual(
        @as(u16, 158),
        table.bucket_count,
    );
    try std.testing.expectEqual(
        @as(u16, 1263),
        table.node_count,
    );
    var contact = contact_for(999, true, false);
    contact.address.setPort(60000);
    try std.testing.expect((try table.admit(.{
        .contact = contact,
        .now_ms = 1,
    })) == .full);
    try std.testing.expectEqual(
        @as(u16, 1263),
        try table.good_count(1),
    );
    try invariant(table);
}

const StackCheck = struct {
    table: *Table,
    failure: ?anyerror = null,

    fn run(self: *StackCheck) void {
        self.check() catch |err| {
            self.failure = err;
        };
    }

    fn check(self: *StackCheck) !void {
        try fill_table(self.table);
        try invariant(self.table);
        var output: [8]message.Contact = undefined;
        const result = try self.table.nearest(.{
            .target = @splat(0xff),
            .now_ms = 0,
            .output = &output,
        });
        try std.testing.expectEqual(
            @as(usize, 8),
            result.len,
        );
    }
};

test "DHT routing table: caller owned full table works on a 256 KiB worker" {
    const table = try std.testing.allocator.create(Table);
    defer std.testing.allocator.destroy(table);
    var task: StackCheck = .{ .table = table };
    const worker = try std.Thread.spawn(.{ .stack_size = 256 * 1024 }, StackCheck.run, .{&task});
    worker.join();
    if (task.failure) |err| return err;
}

const Model = struct {
    index: ?u16 = null,
    response_ms: u64 = 0,
    query_ms: ?u64 = null,
    failures: u2 = 0,

    fn good(self: Model, now_ms: u64) bool {
        return self.index != null and self.failures < 2 and
            (now_ms <= self.response_ms + good_interval_ms or
                (self.query_ms != null and now_ms <= self.query_ms.? + good_interval_ms));
    }
};

fn model_nearest(
    table: *const Table,
    model: [33]Model,
    now_ms: u64,
    target: [20]u8,
    capacity: usize,
) !void {
    var output: [8]message.Contact = undefined;
    const result = try table.nearest(.{
        .target = target,
        .now_ms = now_ms,
        .output = output[0..capacity],
    });
    var available: u16 = 0;
    for (model) |node| available += @intFromBool(node.good(now_ms));
    try std.testing.expectEqual(available, try table.good_count(now_ms));
    try std.testing.expectEqual(@min(@as(usize, available), capacity), result.len);
    var used: [33]bool = @splat(false);
    const key = std.mem.readInt(u160, &target, .big);
    for (result) |contact| {
        var best: ?usize = null;
        var distance: u160 = std.math.maxInt(u160);
        for (model, 0..) |node, value| {
            if (!node.good(now_ms) or used[value]) continue;
            const candidate = @as(u160, value) ^ key;
            if (best == null or candidate < distance) {
                best = value;
                distance = candidate;
            }
        }
        const value = best orelse return error.TestUnexpectedResult;
        used[value] = true;
        try std.testing.expectEqual(
            @as(u16, @intCast(value)),
            std.mem.readInt(u16, contact.id[18..20], .big),
        );
    }
}

fn fuzz_routing(_: void, smith: *std.testing.Smith) !void {
    var table: Table = undefined;
    table.init(.{ .node_id = @splat(0), .ipv6 = false, .now_ms = 0 });
    var model: [33]Model = @splat(.{});
    for (1..10) |value| {
        const index = try add_test(&table, contact_for(@intCast(value), false, false), 0);
        model[value] = .{ .index = index };
    }
    var now_ms: u64 = 0;
    for (0..smith.index(9)) |_| {
        now_ms += smith.index(good_interval_ms / 2 + 1);
        const value = 1 + smith.index(model.len - 1);
        const contact = contact_for(@intCast(value), false, false);
        switch (smith.index(4)) {
            0 => switch (try table.admit(.{
                .contact = contact,
                .now_ms = now_ms,
            })) {
                .added => |index| {
                    for (&model) |*node| {
                        if (node.index == index) node.index = null;
                    }
                    model[value] = .{ .index = index, .response_ms = now_ms };
                },
                .refreshed => {
                    model[value].response_ms = now_ms;
                    model[value].failures = 0;
                },
                .full, .probe_required => {},
            },
            1 => if (model[value].index) |index| {
                try table.note_failure(index, now_ms);
                if (model[value].failures < 2) model[value].failures += 1;
            },
            2 => if (model[value].index != null) {
                try table.observe_query(.{
                    .contact = contact,
                    .now_ms = now_ms,
                });
                model[value].query_ms = now_ms;
            },
            else => {
                try table.remove(contact);
                model[value].index = null;
            },
        }
        try invariant(&table);
        try model_nearest(&table, model, now_ms, smith.value([20]u8), smith.index(9));
    }
}

test "DHT routing table: bounded independent health and XOR model fuzz" {
    try std.testing.fuzz({}, fuzz_routing, .{});
}

test "DHT routing table: IPv6 table splits on public BEP42 identities and refuses hostile IDs" {
    var table: Table = undefined;
    table.init(.{ .node_id = @splat(0), .ipv6 = true, .now_ms = 0 });
    try std.testing.expectError(
        error.DhtWrongAddressFamily,
        add_test(&table, contact_for(1, false, false), 0),
    );
    for (0..bucket_nodes_max * 2) |index| {
        var address = try IpAddress.parseLiteral("[2001:4860::1]:6881");
        address.ip6.bytes[1] = @intCast(index);
        address.ip6.bytes[15] = @intCast(index + 1);
        var random: [20]u8 = @splat(@intCast(index));
        random[19] = @intCast(index);
        const contact: message.Contact = .{
            .id = identity.create(.{ .address = address, .random = random }),
            .address = address,
        };
        switch (try table.admit(.{ .contact = contact, .now_ms = 0 })) {
            .added => {},
            .full => {},
            else => return error.TestUnexpectedResult,
        }
        var forged = contact;
        forged.id[0] ^= 0x80;
        forged.address.ip6.bytes[14] = 0x77;
        try std.testing.expectError(
            error.InvalidDhtNodeId,
            table.admit(.{ .contact = forged, .now_ms = 0 }),
        );
    }
    try std.testing.expect(table.bucket_count > 1);
    try std.testing.expect(try table.good_count(0) > bucket_nodes_max);
    var nearest: [bucket_nodes_max]message.Contact = undefined;
    const contacts = try table.nearest(.{ .target = @splat(0), .now_ms = 0, .output = &nearest });
    try std.testing.expectEqual(@as(usize, bucket_nodes_max), contacts.len);
    for (contacts) |contact| try std.testing.expect(contact.address == .ip6);
    try invariant(&table);
}

fn same_ip(left: IpAddress, right: IpAddress) bool {
    return switch (left) {
        .ip4 => |value| right == .ip4 and std.mem.eql(u8, &value.bytes, &right.ip4.bytes),
        .ip6 => |value| right == .ip6 and std.mem.eql(u8, &value.bytes, &right.ip6.bytes),
    };
}
