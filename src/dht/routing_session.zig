const std = @import("std");
const Io = std.Io;
const message = @import("message.zig");
const identity = @import("identity.zig");
const wire = @import("routing_wire.zig");
const routing = @import("routing_table.zig");
const Hmac = std.crypto.auth.hmac.sha2.HmacSha256;

pub const candidates_max = 64;
pub const active_max = 3;
pub const attempt_timeout_ms = 1000;
pub const attempts_max = 2;
pub const Workspace = wire.Workspace;
pub const Init = struct { node_id: [20]u8, ipv6: bool, secret: [32]u8 };
pub const Add = struct { address: Io.net.IpAddress, id: ?[20]u8 = null };
pub const Take = struct { now_ms: u64, table: *routing.Table, output: []u8 };
pub const Maintain = struct { now_ms: u64, table: *routing.Table, random: [20]u8 };
pub const Receive = struct {
    source: Io.net.IpAddress,
    packet: []const u8,
    now_ms: u64,
    table: *routing.Table,
};
pub const Outbound = struct { address: Io.net.IpAddress, data: []const u8 };
pub const Snapshot = struct {
    queued: u8 = 0,
    active: u8 = 0,
    verified: u64 = 0,
    failed: u64 = 0,
    requests: u64 = 0,
    capacity_denied: u64 = 0,
};
const Phase = enum { ping, find_node, probe };
const Candidate = struct {
    status: enum { unused, queued, active, done, failed } = .unused,
    address: Io.net.IpAddress = undefined,
    id: ?[20]u8 = null,
    phase: Phase = .ping,
    attempts: u8 = 0,
    verified: bool = false,
    priority: bool = true,
    router: bool = false,
    blocked: ?message.Contact = null,
    target: ?[20]u8 = null,
    refresh_bucket: ?u16 = null,
};
const Active = struct {
    candidate: u8,
    address: Io.net.IpAddress,
    expected_id: ?[20]u8,
    transaction: [8]u8,
    deadline_ms: u64,
    phase: Phase,
};

pub const Session = struct {
    node_id: [20]u8,
    evidence: @import("public_identity.zig").Evidence = .{},
    public_address: ?Io.net.IpAddress = null,
    read_only: bool = false,
    ipv6: bool,
    secret: [32]u8,
    sequence: u64 = 0,
    records: [candidates_max]Candidate = @splat(.{}),
    active: [active_max]?Active = @splat(null),
    counters: Snapshot = .{},
    last_now_ms: ?u64 = null,
    referrals_left: u8 = candidates_max,
    refresh_after_ms: [routing.buckets_max]u64 = @splat(0),

    pub fn init(options: Init) Session {
        return .{ .node_id = options.node_id, .ipv6 = options.ipv6, .secret = options.secret };
    }

    pub fn add(self: *Session, options: Add) !void {
        const counts = self.snapshot();
        if (counts.queued == 0 and counts.active == 0) self.referrals_left = candidates_max;
        _ = try self.add_inner(options, true);
    }

    fn add_inner(self: *Session, options: Add, restart: bool) !bool {
        try message.validate_address(options.address);
        if ((options.address == .ip6) != self.ipv6) return error.DhtWrongAddressFamily;
        if (options.id) |id| {
            if (std.mem.eql(u8, &id, &self.node_id)) return false;
            try identity.validate(.{ .address = options.address, .id = id });
        }
        var free: ?usize = null;
        for (&self.records, 0..) |*record, index| {
            if (record.status == .unused) {
                if (free == null) free = index;
                continue;
            }
            if (record.status == .done or record.status == .failed) {
                if (free == null) free = index;
                if (restart and record.address.eql(&options.address)) {
                    record.* = .{
                        .status = .queued,
                        .address = options.address,
                        .id = options.id,
                        .router = options.id == null,
                    };
                    return true;
                }
            }
            if (record.address.eql(&options.address)) return false;
            if (options.id) |id| if (record.id) |previous| {
                if (std.mem.eql(u8, &id, &previous)) return false;
            };
        }
        const index = free orelse {
            self.counters.capacity_denied +|= 1;
            return error.TooManyDhtNodes;
        };
        self.records[index] = .{
            .status = .queued,
            .address = options.address,
            .id = options.id,
            .priority = restart,
            .router = options.id == null,
        };
        return true;
    }

    pub fn forget(self: *Session, address: Io.net.IpAddress) void {
        for (&self.records, 0..) |*record, index| {
            if (record.status == .unused or !record.address.eql(&address)) continue;
            for (&self.active) |*active| {
                if (active.*) |value| if (value.candidate == index) {
                    active.* = null;
                };
            }
            record.status = .unused;
        }
        for (&self.active) |*active| {
            if (active.*) |value| if (value.address.eql(&address)) {
                queue(&self.records[value.candidate], .find_node);
                active.* = null;
            };
        }
    }

    pub fn snapshot(self: *const Session) Snapshot {
        var result = self.counters;
        for (self.records) |record| {
            if (record.status == .queued) result.queued += 1;
        }
        for (self.active) |active| if (active != null) {
            result.active += 1;
        };
        return result;
    }

    pub fn take(self: *Session, options: Take) !?Outbound {
        if (options.output.len < 256) return error.BufferTooSmall;
        if (overlap(std.mem.asBytes(self), options.output) or
            overlap(std.mem.asBytes(options.table), options.output)) return error.BufferOverlap;
        try self.expire(options.now_ms, options.table);
        var free: ?usize = null;
        for (self.active, 0..) |active, index| if (active == null) {
            free = index;
            break;
        };
        const slot = free orelse return null;
        const index = self.queued_candidate() orelse return null;
        const record = &self.records[index];
        const contact: Add = if (record.phase == .probe) .{
            .address = record.blocked.?.address,
            .id = record.blocked.?.id,
        } else .{ .address = record.address, .id = record.id };
        const finish = std.math.add(u64, options.now_ms, attempt_timeout_ms) catch
            return error.DhtTimerOverflow;
        const transaction_id = try self.transaction();
        const data = try wire.encode(.{
            .kind = if (record.phase == .find_node) .find_node else .ping,
            .id = self.node_id,
            .transaction = transaction_id,
            .ipv6 = self.ipv6,
            .target = record.target,
            .read_only = self.read_only,
        }, options.output);
        self.active[slot] = .{
            .candidate = index,
            .address = contact.address,
            .expected_id = contact.id,
            .transaction = transaction_id,
            .deadline_ms = finish,
            .phase = record.phase,
        };
        record.status = .active;
        record.attempts += 1;
        self.counters.requests +|= 1;
        return .{ .address = contact.address, .data = data };
    }

    pub fn receive(self: *Session, options: Receive, workspace: *Workspace) !bool {
        const workspace_bytes = std.mem.asBytes(workspace);
        if (overlap(std.mem.asBytes(self), options.packet) or
            overlap(std.mem.asBytes(options.table), options.packet) or
            overlap(workspace_bytes, options.packet) or
            overlap(workspace_bytes, std.mem.asBytes(self)) or
            overlap(workspace_bytes, std.mem.asBytes(options.table))) return error.BufferOverlap;
        try self.expire(options.now_ms, options.table);
        if (options.packet.len > message.packet_bytes_max) return false;
        const parsed = message.envelope(options.packet, &workspace.nodes) catch return false;
        const index = self.matches(options.source, parsed.transaction) orelse return false;
        const active = self.active[index].?;
        const kind: wire.Kind = if (active.phase == .find_node) .find_node else .ping;
        const reply = wire.decode(parsed, kind, &workspace.contacts) catch return false;
        if (reply == .failure) {
            try self.failed_request(index, options.now_ms, options.table);
            return true;
        }
        const success = reply.success;
        const record = &self.records[active.candidate];
        const compliant = compliant_identity(active.address, success.id);
        if (!compliant and (!record.router or active.phase == .probe)) return false;
        if (std.mem.eql(u8, &success.id, &self.node_id)) return false;
        if (active.expected_id) |id| if (!std.mem.eql(u8, &id, &success.id)) return false;
        if (success.observed_address) |address| {
            if (self.evidence.observe(active.address, address, options.now_ms)) |accepted|
                self.public_address = accepted;
        }
        self.active[index] = null;
        if (active.phase == .probe) {
            const contact: message.Contact = .{ .id = success.id, .address = active.address };
            _ = try self.admit(options.table, contact, options.now_ms);
            queue(record, .find_node);
        } else if (active.phase == .ping) {
            record.id = success.id;
            record.verified = true;
            self.counters.verified +|= 1;
            if (compliant) {
                try self.admit_candidate(active.candidate, options.table, options.now_ms);
            } else queue(record, .find_node);
        } else {
            if (try options.table.find(active.address)) |known| {
                const previous = try options.table.contact_at(known);
                if (std.mem.eql(u8, &previous.id, &success.id)) {
                    _ = try self.admit(options.table, previous, options.now_ms);
                }
            }
            try self.refreshed(record, options.table, options.now_ms);
            record.status = .done;
        }
        for (success.contacts) |contact| {
            try self.referral(contact, options.table, options.now_ms, record.target);
        }
        return true;
    }

    pub fn expire(self: *Session, now_ms: u64, table: *routing.Table) !void {
        try self.check_clock(now_ms);
        for (self.active, 0..) |active, index| {
            const value = active orelse continue;
            if (now_ms < value.deadline_ms) continue;
            try self.failed_request(index, now_ms, table);
        }
    }

    pub fn next_deadline(self: *const Session, global_ms: u64) u64 {
        var deadline = global_ms;
        for (self.active) |active| if (active) |value| {
            deadline = @min(deadline, value.deadline_ms);
        };
        return deadline;
    }

    pub fn send_failed(
        self: *Session,
        address: Io.net.IpAddress,
        now_ms: u64,
        table: *routing.Table,
    ) !void {
        try self.check_clock(now_ms);
        for (self.active, 0..) |active, index| {
            if (active) |value| if (value.address.eql(&address)) {
                try self.failed_request(index, now_ms, table);
                return;
            };
        }
    }

    fn failed_request(self: *Session, index: usize, now_ms: u64, table: *routing.Table) !void {
        const active = self.active[index].?;
        try note_failure(table, active, now_ms);
        self.active[index] = null;
        const record = &self.records[active.candidate];
        if (record.attempts < attempts_max) {
            record.status = .queued;
        } else if (active.phase == .probe) {
            try self.admit_candidate(active.candidate, table, now_ms);
        } else {
            try self.cooldown(record, now_ms);
            self.fail(active.candidate);
        }
    }

    fn admit_candidate(self: *Session, index: u8, table: *routing.Table, now_ms: u64) !void {
        const record = &self.records[index];
        const result = try self.admit(table, .{
            .id = record.id.?,
            .address = record.address,
        }, now_ms);
        if (result) |admission| {
            if (admission == .full) self.counters.capacity_denied +|= 1;
            if (admission == .probe_required) {
                record.blocked = try table.contact_at(admission.probe_required);
                queue(record, .probe);
                return;
            }
        } else {
            try self.cooldown(record, now_ms);
            self.fail(index);
            return;
        }
        queue(record, .find_node);
    }

    fn admit(
        _: *Session,
        table: *routing.Table,
        contact: message.Contact,
        now_ms: u64,
    ) !?routing.Admission {
        for (0..2) |attempt| {
            return table.admit(.{ .contact = contact, .now_ms = now_ms }) catch |err| switch (err) {
                error.DhtAddressConflict, error.DhtIdentityConflict => {
                    if (attempt == 1) return null;
                    if (!try clear_bad_conflicts(table, contact, now_ms)) return null;
                    continue;
                },
                error.DhtWrongAddressFamily,
                error.OwnDhtNode,
                error.InvalidDhtNodeId,
                error.InvalidDhtAddress,
                error.InvalidPort,
                error.DhtRoutingCapacity,
                => null,
                else => return err,
            };
        }
        return null;
    }

    fn referral(
        self: *Session,
        contact: message.Contact,
        table: *routing.Table,
        now_ms: u64,
        target: ?[20]u8,
    ) !void {
        if ((contact.address == .ip6) != self.ipv6) return;
        identity.validate(.{ .address = contact.address, .id = contact.id }) catch return;
        if (std.mem.eql(u8, &contact.id, &self.node_id)) return;
        if (try table.find(contact.address)) |index| {
            if (table.entries[index].health(now_ms) == .good) return;
        }
        if (self.referrals_left == 0) {
            self.counters.capacity_denied +|= 1;
            return;
        }
        const candidate: Add = .{ .address = contact.address, .id = contact.id };
        const added = self.add_inner(candidate, false) catch |err| switch (err) {
            error.TooManyDhtNodes,
            error.DhtWrongAddressFamily,
            error.InvalidDhtNodeId,
            error.InvalidDhtAddress,
            error.InvalidPort,
            => return,
        };
        if (added) {
            self.referrals_left -= 1;
            for (&self.records) |*record| {
                if (record.status == .queued and record.address.eql(&contact.address)) {
                    record.target = target;
                    break;
                }
            }
        }
    }

    pub fn maintain(self: *Session, options: Maintain) !bool {
        try self.expire(options.now_ms, options.table);
        if (try options.table.stale_bucket(options.now_ms) == null) return false;
        for (options.table.buckets[0..options.table.bucket_count], 0..) |bucket, bucket_index| {
            if (options.now_ms - bucket.last_changed_ms < routing.good_interval_ms or
                options.now_ms < self.refresh_after_ms[bucket_index]) continue;
            if (self.refreshing_bucket(options.table, @intCast(bucket_index))) continue;
            const index = self.refresh_contact(
                options.table,
                @intCast(bucket_index),
                options.now_ms,
            ) orelse continue;
            const target = try options.table.refresh_target(.{
                .bucket_index = @intCast(bucket_index),
                .random = options.random,
            });
            const next = std.math.add(u64, options.now_ms, routing.good_interval_ms) catch
                return error.DhtTimerOverflow;
            const counts = self.snapshot();
            const contact = try options.table.contact_at(index);
            const candidate: Add = .{
                .address = contact.address,
                .id = if (options.table.entries[index].health(options.now_ms) == .bad)
                    null
                else
                    contact.id,
            };
            const added = self.add_inner(candidate, true) catch |err| switch (err) {
                error.TooManyDhtNodes => return false,
                else => return err,
            };
            if (!added) continue;
            if (counts.queued == 0 and counts.active == 0) self.referrals_left = candidates_max;
            for (&self.records) |*record| {
                if (record.status == .queued and record.address.eql(&contact.address)) {
                    record.target = target;
                    record.refresh_bucket = @intCast(bucket_index);
                    break;
                }
            }
            self.refresh_after_ms[bucket_index] = next;
            return true;
        }
        return false;
    }

    fn refreshing_bucket(
        self: *const Session,
        table: *const routing.Table,
        bucket_index: u16,
    ) bool {
        for (self.records) |record| {
            if (record.status != .queued and record.status != .active) continue;
            if (record.refresh_bucket == null) continue;
            const target = record.target orelse continue;
            const checked = table.refresh_target(.{
                .bucket_index = bucket_index,
                .random = target,
            }) catch continue;
            if (std.mem.eql(u8, &target, &checked)) return true;
        }
        return false;
    }

    fn refresh_contact(
        self: *const Session,
        table: *const routing.Table,
        bucket_index: u16,
        now_ms: u64,
    ) ?u16 {
        var selected: ?u16 = null;
        var rank: u8 = 3;
        const bucket = table.buckets[bucket_index];
        for (bucket.nodes[0..bucket.count]) |index| {
            const entry = &table.entries[index];
            var busy = false;
            for (self.records) |record| {
                if (record.status != .queued and record.status != .active) continue;
                if (record.address.eql(&entry.contact.address)) busy = true;
            }
            if (busy) continue;
            const current: u8 = switch (entry.health(now_ms)) {
                .good => 0,
                .questionable => 1,
                .bad => 2,
            };
            if (current < rank) {
                selected = index;
                rank = current;
            }
        }
        return selected;
    }

    fn cooldown(self: *Session, record: *const Candidate, now_ms: u64) !void {
        const bucket = record.refresh_bucket orelse return;
        const next = std.math.add(u64, now_ms, routing.good_interval_ms) catch
            return error.DhtTimerOverflow;
        self.refresh_after_ms[bucket] = next;
    }

    fn refreshed(
        self: *Session,
        record: *const Candidate,
        table: *routing.Table,
        now_ms: u64,
    ) !void {
        if (record.refresh_bucket == null) return;
        const target = record.target orelse return;
        try self.cooldown(record, now_ms);
        for (0..table.bucket_count) |index| {
            const checked = try table.refresh_target(.{
                .bucket_index = @intCast(index),
                .random = target,
            });
            if (!std.mem.eql(u8, &target, &checked)) continue;
            try table.mark_refreshed(.{ .bucket_index = @intCast(index), .now_ms = now_ms });
            return;
        }
        return error.InvalidDhtBucketIndex;
    }

    fn queued_candidate(self: *const Session) ?u8 {
        var selected: ?u8 = null;
        for (self.records, 0..) |record, index| {
            if (record.status != .queued) continue;
            const address = if (record.phase == .probe)
                record.blocked.?.address
            else
                record.address;
            var busy = false;
            for (self.active) |active| if (active) |value| {
                if (value.address.eql(&address)) busy = true;
            };
            if (busy) continue;
            if (selected) |previous| {
                const other = self.records[previous];
                if (record.priority != other.priority) {
                    if (!record.priority) continue;
                } else if (!self.closer(record, other)) continue;
            }
            selected = @intCast(index);
        }
        return selected;
    }

    fn closer(self: *const Session, left: Candidate, right: Candidate) bool {
        const first = left.id orelse return right.id != null;
        const second = right.id orelse return false;
        const left_target = left.target orelse self.node_id;
        const right_target = right.target orelse self.node_id;
        for (first, second, left_target, right_target) |a, b, x, y| {
            if (a ^ x != b ^ y) return a ^ x < b ^ y;
        }
        return false;
    }

    fn transaction(self: *Session) ![8]u8 {
        for (0..16) |_| {
            const counter = std.math.add(u64, self.sequence, 1) catch
                return error.DhtTransactionExhausted;
            var source: [32]u8 = @splat(0);
            @memcpy(source[0..22], "zigtorrent-dht-route-v");
            std.mem.writeInt(u64, source[24..32], counter, .big);
            var digest: [32]u8 = undefined;
            Hmac.create(&digest, &source, &self.secret);
            self.sequence = counter;
            const result = digest[0..8].*;
            var collision = false;
            for (self.active) |active| if (active) |value| {
                if (std.mem.eql(u8, &result, &value.transaction)) collision = true;
            };
            if (!collision) return result;
        }
        return error.DhtTransactionCollision;
    }

    fn matches(self: *const Session, source: Io.net.IpAddress, transaction_id: []const u8) ?usize {
        for (self.active, 0..) |active, index| if (active) |value| {
            if (value.address.eql(&source) and
                std.mem.eql(u8, &value.transaction, transaction_id)) return index;
        };
        return null;
    }

    fn check_clock(self: *Session, now_ms: u64) !void {
        if (self.last_now_ms) |last| if (now_ms < last) return error.DhtClockBackwards;
        self.last_now_ms = now_ms;
    }

    fn fail(self: *Session, index: u8) void {
        self.records[index].status = .failed;
        self.counters.failed +|= 1;
    }
};

fn clear_bad_conflicts(table: *routing.Table, contact: message.Contact, now_ms: u64) !bool {
    var found = false;
    for (table.used_entries()) |*entry| {
        if (!entry.active or !conflicting(entry.contact, contact)) continue;
        if (entry.health(now_ms) != .bad) return false;
        found = true;
    }
    if (!found) return false;
    for (table.used_entries()) |*entry| {
        if (!entry.active or !conflicting(entry.contact, contact)) continue;
        try table.remove(entry.contact);
    }
    return true;
}

fn conflicting(left: message.Contact, right: message.Contact) bool {
    return left.address.eql(&right.address) or std.mem.eql(u8, &left.id, &right.id);
}

fn queue(record: *Candidate, phase: Phase) void {
    record.status = .queued;
    record.phase = phase;
    record.attempts = 0;
}

fn note_failure(table: *routing.Table, active: Active, now_ms: u64) !void {
    const expected = active.expected_id orelse return;
    const index = try table.find(active.address) orelse return;
    const contact = try table.contact_at(index);
    if (!std.mem.eql(u8, &expected, &contact.id)) return;
    try table.note_failure(index, now_ms);
}

fn compliant_identity(address: Io.net.IpAddress, id: [20]u8) bool {
    identity.validate(.{ .address = address, .id = id }) catch return false;
    return true;
}

fn overlap(first: []const u8, second: []const u8) bool {
    if (first.len == 0 or second.len == 0) return false;
    const left: u128 = @intFromPtr(first.ptr);
    const right: u128 = @intFromPtr(second.ptr);
    return left < right + second.len and right < left + first.len;
}

const test_id: [20]u8 = @splat(0);

fn test_session() Session {
    return Session.init(.{ .node_id = test_id, .ipv6 = false, .secret = @splat(42) });
}

fn test_contact(port: u16, value: u8) message.Contact {
    return .{ .id = @splat(value), .address = .{ .ip4 = .loopback(port) } };
}

fn test_table() !*routing.Table {
    const table = try std.testing.allocator.create(routing.Table);
    table.init(.{ .node_id = test_id, .ipv6 = false, .now_ms = 0 });
    return table;
}

fn test_reply(
    outbound: Outbound,
    id: [20]u8,
    contacts: ?[]const message.Contact,
    output: []u8,
) ![]const u8 {
    var nodes: [64]@import("../bencode.zig").Node = undefined;
    const parsed = try message.envelope(outbound.data, &nodes);
    const transaction_id = parsed.transaction[0..8].*;
    var writer: Io.Writer = .fixed(output);
    try writer.writeAll("d1:rd2:id20:");
    try writer.writeAll(&id);
    if (contacts) |values| {
        try writer.print("5:nodes{d}:", .{values.len * 26});
        for (values) |contact| {
            try writer.writeAll(&contact.id);
            try writer.writeAll(&contact.address.ip4.bytes);
            var port: [2]u8 = undefined;
            std.mem.writeInt(u16, &port, contact.address.getPort(), .big);
            try writer.writeAll(&port);
        }
    }
    try writer.writeAll("e1:t8:");
    try writer.writeAll(&transaction_id);
    try writer.writeAll("1:y1:re");
    return output[0..writer.end];
}

fn test_answer(
    session: *Session,
    table: *routing.Table,
    workspace: *Workspace,
    outbound: Outbound,
    id: [20]u8,
    contacts: ?[]const message.Contact,
    now_ms: u64,
) !bool {
    var output: [1024]u8 = undefined;
    return session.receive(.{
        .source = outbound.address,
        .packet = try test_reply(outbound, id, contacts, &output),
        .now_ms = now_ms,
        .table = table,
    }, workspace);
}

test "DHT routing session: parallelism retries two failures and fixed deadlines" {
    const table = try test_table();
    defer std.testing.allocator.destroy(table);
    var session = test_session();
    var output: [256]u8 = undefined;
    for (0..4) |i| try session.add(.{ .address = .{ .ip4 = .loopback(@intCast(1000 + i)) } });
    for (0..3) |_| try std.testing.expect((try session.take(.{
        .now_ms = 0,
        .table = table,
        .output = &output,
    })) != null);
    try std.testing.expect((try session.take(.{
        .now_ms = 0,
        .table = table,
        .output = &output,
    })) == null);
    try std.testing.expectEqual(@as(u64, 1000), session.next_deadline(5000));
    try session.expire(999, table);
    try std.testing.expectEqual(@as(u8, 3), session.snapshot().active);
    try session.expire(1000, table);
    for (0..3) |_| _ = try session.take(.{ .now_ms = 1000, .table = table, .output = &output });
    try session.expire(2000, table);
    try std.testing.expectEqual(@as(u64, 3), session.snapshot().failed);
    try std.testing.expectEqual(@as(u8, 1), session.snapshot().queued);
    try std.testing.expectEqual(@as(u64, 6), session.snapshot().requests);
}

test "DHT routing session: source transaction ID and deadline must all match" {
    const table = try test_table();
    defer std.testing.allocator.destroy(table);
    var session = test_session();
    var workspace: Workspace = .{};
    var output: [256]u8 = undefined;
    const contact = test_contact(1000, 1);
    try session.add(.{ .address = contact.address, .id = contact.id });
    const outbound = (try session.take(.{ .now_ms = 0, .table = table, .output = &output })).?;
    try std.testing.expect(!try test_answer(
        &session,
        table,
        &workspace,
        outbound,
        @splat(2),
        null,
        1,
    ));
    var reply_buffer: [256]u8 = undefined;
    const reply = try test_reply(outbound, contact.id, null, &reply_buffer);
    try std.testing.expect(!try session.receive(.{
        .source = test_contact(9999, 1).address,
        .packet = reply,
        .now_ms = 1,
        .table = table,
    }, &workspace));
    reply_buffer[reply.len - 10] ^= 1;
    try std.testing.expect(!try session.receive(.{
        .source = contact.address,
        .packet = reply,
        .now_ms = 1,
        .table = table,
    }, &workspace));
    const valid = try test_reply(outbound, contact.id, null, &reply_buffer);
    try std.testing.expect(try session.receive(.{
        .source = contact.address,
        .packet = valid,
        .now_ms = 1,
        .table = table,
    }, &workspace));
    try std.testing.expect((try table.find(contact.address)) != null);
    const find = (try session.take(.{ .now_ms = 1, .table = table, .output = &output })).?;
    try std.testing.expect(!try session.receive(.{
        .source = contact.address,
        .packet = valid,
        .now_ms = 2,
        .table = table,
    }, &workspace));
    try std.testing.expect(!try test_answer(
        &session,
        table,
        &workspace,
        find,
        contact.id,
        null,
        2,
    ));
    try std.testing.expect(try test_answer(&session, table, &workspace, find, contact.id, &.{}, 2));
    try std.testing.expectEqual(@as(u64, 1), session.snapshot().verified);
    try std.testing.expectEqual(@as(u8, 0), session.snapshot().active);
}

test "DHT routing session: three node bootstrap verifies referrals and terminates cycles" {
    const table = try test_table();
    defer std.testing.allocator.destroy(table);
    var session = test_session();
    var workspace: Workspace = .{};
    var output: [256]u8 = undefined;
    const contacts = [_]message.Contact{
        test_contact(1000, 1), test_contact(1001, 2), test_contact(1002, 3),
    };
    try session.add(.{ .address = contacts[0].address });
    var count: usize = 0;
    while (try session.take(.{ .now_ms = count, .table = table, .output = &output })) |outbound| {
        const parsed = try message.envelope(outbound.data, &workspace.nodes);
        const active = session.active[session.matches(outbound.address, parsed.transaction).?].?;
        const index = outbound.address.getPort() - 1000;
        const peers: ?[]const message.Contact = if (active.phase == .find_node) &contacts else null;
        try std.testing.expect(try test_answer(
            &session,
            table,
            &workspace,
            outbound,
            contacts[index].id,
            peers,
            count,
        ));
        count += 1;
        if (count > 6) return error.ReferralCycle;
    }
    try std.testing.expectEqual(@as(usize, 6), count);
    try std.testing.expectEqual(@as(u64, 3), session.snapshot().verified);
    var nearest: [8]message.Contact = undefined;
    const result = try table.nearest(.{ .target = test_id, .now_ms = count, .output = &nearest });
    try std.testing.expectEqual(@as(usize, 3), result.len);
}

test "DHT routing session: a non-BEP42 router seeds traversal without entering the table" {
    const table = try test_table();
    defer std.testing.allocator.destroy(table);
    var session = test_session();
    var workspace: Workspace = .{};
    var output: [256]u8 = undefined;
    const router: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 8, 8, 8, 8 }, .port = 6881 } };
    const referred = [_]message.Contact{test_contact(1000, 1)};
    try session.add(.{ .address = router });
    const ping = (try session.take(.{ .now_ms = 0, .table = table, .output = &output })).?;
    const router_id: [20]u8 = @splat(9);
    try std.testing.expect(try test_answer(&session, table, &workspace, ping, router_id, null, 0));
    const find = (try session.take(.{ .now_ms = 1, .table = table, .output = &output })).?;
    try std.testing.expect(find.address.eql(&router));
    try std.testing.expect(
        try test_answer(&session, table, &workspace, find, router_id, &referred, 1),
    );
    try std.testing.expect((try table.find(router)) == null);
    const next = (try session.take(.{ .now_ms = 2, .table = table, .output = &output })).?;
    try std.testing.expect(next.address.eql(&referred[0].address));
    var stranger = test_session();
    try stranger.add(.{ .address = router });
    stranger.records[0].router = false;
    const refused = (try stranger.take(.{ .now_ms = 0, .table = table, .output = &output })).?;
    try std.testing.expect(
        !try test_answer(&stranger, table, &workspace, refused, router_id, null, 0),
    );
}

test "DHT routing session: late response at exact deadline cannot admit a node" {
    const table = try test_table();
    defer std.testing.allocator.destroy(table);
    var session = test_session();
    var workspace: Workspace = .{};
    var output: [256]u8 = undefined;
    const contact = test_contact(1000, 1);
    try session.add(.{ .address = contact.address });
    const outbound = (try session.take(.{ .now_ms = 0, .table = table, .output = &output })).?;
    try std.testing.expect(!try test_answer(
        &session,
        table,
        &workspace,
        outbound,
        contact.id,
        null,
        1000,
    ));
    try std.testing.expect((try table.find(contact.address)) == null);
    const retry = (try session.take(.{ .now_ms = 1000, .table = table, .output = &output })).?;
    try session.send_failed(retry.address, 1000, table);
    try std.testing.expectEqual(@as(u64, 1), session.snapshot().failed);
}

test "DHT routing session: forget invalidates in flight and tombstones are reusable" {
    const table = try test_table();
    defer std.testing.allocator.destroy(table);
    var session = test_session();
    var workspace: Workspace = .{};
    var output: [256]u8 = undefined;
    const contact = test_contact(1000, 1);
    try session.add(.{ .address = contact.address });
    const outbound = (try session.take(.{ .now_ms = 0, .table = table, .output = &output })).?;
    var old_reply: [256]u8 = undefined;
    const stale = try test_reply(outbound, contact.id, null, &old_reply);
    session.forget(contact.address);
    try std.testing.expectEqual(@as(u8, 0), session.snapshot().active);
    try session.add(.{ .address = contact.address, .id = contact.id });
    _ = try session.take(.{ .now_ms = 1, .table = table, .output = &output });
    try std.testing.expect(!try session.receive(.{
        .source = contact.address,
        .packet = stale,
        .now_ms = 1,
        .table = table,
    }, &workspace));
    try std.testing.expectEqual(@as(u8, 1), session.snapshot().active);
}

test "DHT routing session: conflicts reject candidates without evicting live contacts" {
    const table = try test_table();
    defer std.testing.allocator.destroy(table);
    var session = test_session();
    var workspace: Workspace = .{};
    var output: [256]u8 = undefined;
    const old = test_contact(1000, 2);
    _ = try table.admit(.{ .contact = old, .now_ms = 0 });
    try session.add(.{ .address = old.address, .id = @splat(1) });
    const outbound = (try session.take(.{ .now_ms = 0, .table = table, .output = &output })).?;
    try std.testing.expect(try test_answer(
        &session,
        table,
        &workspace,
        outbound,
        @splat(1),
        null,
        1,
    ));
    try std.testing.expectEqual(@as(u64, 1), session.snapshot().failed);
    const index = (try table.find(old.address)).?;
    try std.testing.expectEqualSlices(u8, &old.id, &(try table.contact_at(index)).id);
}

fn fill_questionable(table: *routing.Table) !void {
    for (0..8) |i| {
        const contact = test_contact(@intCast(1000 + i), @intCast(128 + i));
        _ = try table.admit(.{ .contact = contact, .now_ms = 0 });
    }
}

test "DHT routing session: questionable replacement requires two incumbent timeouts" {
    const table = try test_table();
    defer std.testing.allocator.destroy(table);
    try fill_questionable(table);
    var session = test_session();
    var workspace: Workspace = .{};
    var output: [256]u8 = undefined;
    const now = routing.good_interval_ms + 1;
    const candidate = test_contact(2000, 140);
    try session.add(.{ .address = candidate.address, .id = candidate.id });
    const ping = (try session.take(.{ .now_ms = now, .table = table, .output = &output })).?;
    try std.testing.expect(try test_answer(
        &session,
        table,
        &workspace,
        ping,
        candidate.id,
        null,
        now,
    ));
    const probe = (try session.take(.{ .now_ms = now, .table = table, .output = &output })).?;
    const incumbent = probe.address;
    try std.testing.expect(!incumbent.eql(&candidate.address));
    try session.expire(now + 1000, table);
    try std.testing.expect((try table.find(candidate.address)) == null);
    _ = try session.take(.{ .now_ms = now + 1000, .table = table, .output = &output });
    try session.expire(now + 2000, table);
    try std.testing.expect((try table.find(candidate.address)) != null);
    try std.testing.expect((try table.find(incumbent)) == null);
    const find = (try session.take(.{
        .now_ms = now + 2000,
        .table = table,
        .output = &output,
    })).?;
    try std.testing.expect(find.address.eql(&candidate.address));
}

test "DHT routing session: answering incumbent survives replacement probe" {
    const table = try test_table();
    defer std.testing.allocator.destroy(table);
    try fill_questionable(table);
    var session = test_session();
    var workspace: Workspace = .{};
    var output: [256]u8 = undefined;
    const now = routing.good_interval_ms + 1;
    const candidate = test_contact(2000, 140);
    try session.add(.{ .address = candidate.address, .id = candidate.id });
    const ping = (try session.take(.{ .now_ms = now, .table = table, .output = &output })).?;
    _ = try test_answer(&session, table, &workspace, ping, candidate.id, null, now);
    const probe = (try session.take(.{ .now_ms = now, .table = table, .output = &output })).?;
    const index = (try table.find(probe.address)).?;
    const incumbent = try table.contact_at(index);
    try std.testing.expect(try test_answer(
        &session,
        table,
        &workspace,
        probe,
        incumbent.id,
        null,
        now,
    ));
    try std.testing.expect((try table.find(candidate.address)) == null);
    try std.testing.expect((try table.find(incumbent.address)) != null);
}

test "DHT routing session: bounds reuse capacity and local arithmetic errors" {
    const table = try test_table();
    defer std.testing.allocator.destroy(table);
    var session = test_session();
    for (0..64) |i| try session.add(.{ .address = .{ .ip4 = .loopback(@intCast(i + 1000)) } });
    const extra: Add = .{ .address = .{ .ip4 = .loopback(2000) } };
    try std.testing.expectError(error.TooManyDhtNodes, session.add(extra));
    var output: [256]u8 = undefined;
    const outbound = (try session.take(.{ .now_ms = 0, .table = table, .output = &output })).?;
    try session.send_failed(outbound.address, 0, table);
    _ = try session.take(.{ .now_ms = 0, .table = table, .output = &output });
    try session.send_failed(outbound.address, 0, table);
    try session.add(.{ .address = .{ .ip4 = .loopback(2000) } });
    try std.testing.expectEqual(@as(u8, 64), session.snapshot().queued);
    try std.testing.expectError(error.DhtTimerOverflow, session.take(.{
        .now_ms = std.math.maxInt(u64),
        .table = table,
        .output = &output,
    }));
    try std.testing.expectError(error.DhtClockBackwards, session.expire(0, table));
}

const StackTask = struct {
    table: *routing.Table,
    failure: ?anyerror = null,

    fn run(self: *StackTask) void {
        self.check() catch |err| {
            self.failure = err;
        };
    }

    fn check(self: *StackTask) !void {
        var session = test_session();
        var workspace: Workspace = .{};
        var output: [256]u8 = undefined;
        const contact = test_contact(1000, 1);
        try session.add(.{ .address = contact.address });
        const outbound = (try session.take(.{
            .now_ms = 0,
            .table = self.table,
            .output = &output,
        })).?;
        if (!try test_answer(&session, self.table, &workspace, outbound, contact.id, null, 0)) {
            return error.UnexpectedDrop;
        }
    }
};

test "DHT routing session: actual bounded 256KiB worker stack" {
    const table = try test_table();
    defer std.testing.allocator.destroy(table);
    var task: StackTask = .{ .table = table };
    const thread = try std.Thread.spawn(.{ .stack_size = 256 * 1024 }, StackTask.run, .{&task});
    thread.join();
    if (task.failure) |err| return err;
}

test "DHT routing session: bounded virtual event fuzz" {
    try std.testing.fuzz({}, fuzz_session, .{});
}

fn fuzz_session(_: void, smith: *std.testing.Smith) !void {
    var table: routing.Table = undefined;
    table.init(.{ .node_id = test_id, .ipv6 = false, .now_ms = 0 });
    var session = test_session();
    var workspace: Workspace = .{};
    var output: [256]u8 = undefined;
    var now_ms: u64 = 0;
    var outbound: ?Outbound = null;
    for (0..32) |_| {
        now_ms += if (smith.index(8) == 0) routing.good_interval_ms else smith.index(1100);
        const port: u16 = @intCast(1000 + smith.index(80));
        switch (smith.index(7)) {
            0 => session.add(.{ .address = .{ .ip4 = .loopback(port) } }) catch |err| {
                if (err != error.TooManyDhtNodes) return err;
            },
            1 => {
                if (try session.take(.{
                    .now_ms = now_ms,
                    .table = &table,
                    .output = &output,
                })) |value| outbound = value;
            },
            2 => if (outbound) |value| {
                const id: [20]u8 = @splat(@as(u8, @intCast(1 + smith.index(254))));
                _ = try test_answer(&session, &table, &workspace, value, id, &.{}, now_ms);
            },
            3 => try session.expire(now_ms, &table),
            4 => session.forget(.{ .ip4 = .loopback(port) }),
            5 => {
                var random: [20]u8 = undefined;
                for (&random) |*byte| byte.* = smith.value(u8);
                _ = try session.maintain(.{ .now_ms = now_ms, .table = &table, .random = random });
            },
            else => try session.send_failed(.{ .ip4 = .loopback(port) }, now_ms, &table),
        }
        const snapshot = session.snapshot();
        try std.testing.expect(snapshot.active <= active_max);
        try std.testing.expect(snapshot.queued + snapshot.active <= candidates_max);
    }
}

test "DHT routing session: HMAC transaction collisions are skipped and exhaustion is explicit" {
    const table = try test_table();
    defer std.testing.allocator.destroy(table);
    var session = test_session();
    var output: [256]u8 = undefined;
    try session.add(.{ .address = test_contact(1000, 1).address });
    try session.add(.{ .address = test_contact(1001, 2).address });
    _ = try session.take(.{ .now_ms = 0, .table = table, .output = &output });
    const previous = session.active[0].?.transaction;
    session.sequence = 0;
    _ = try session.take(.{ .now_ms = 0, .table = table, .output = &output });
    const next = session.active[1].?.transaction;
    try std.testing.expect(!std.mem.eql(u8, &previous, &next));
    try std.testing.expectEqual(@as(u64, 2), session.sequence);
    try session.add(.{ .address = test_contact(1002, 3).address });
    session.sequence = std.math.maxInt(u64);
    try std.testing.expectError(error.DhtTransactionExhausted, session.take(.{
        .now_ms = 0,
        .table = table,
        .output = &output,
    }));
    try std.testing.expectEqual(@as(u8, 2), session.snapshot().active);
}

test "DHT routing session: referrals filter families identities and round saturation" {
    const table = try test_table();
    defer std.testing.allocator.destroy(table);
    var session = test_session();
    try session.referral(.{
        .address = .{ .ip6 = .{ .bytes = @splat(1), .port = 1000 } },
        .id = @splat(1),
    }, table, 0, null);
    try session.referral(.{
        .address = .{ .ip4 = .{ .bytes = .{ 8, 8, 8, 8 }, .port = 1000 } },
        .id = @splat(1),
    }, table, 0, null);
    try std.testing.expectEqual(@as(u8, 0), session.snapshot().queued);
    for (0..65) |i| {
        try session.referral(test_contact(@intCast(1000 + i), @intCast(i + 1)), table, 0, null);
    }
    try std.testing.expectEqual(@as(u8, 64), session.snapshot().queued);
    try std.testing.expectEqual(@as(u64, 1), session.snapshot().capacity_denied);
    for (&session.records) |*record| record.status = .done;
    try session.referral(test_contact(3000, 100), table, 0, null);
    try std.testing.expectEqual(@as(u8, 0), session.snapshot().queued);
    try session.add(.{ .address = test_contact(4000, 101).address });
    try std.testing.expectEqual(@as(u8, 64), session.referrals_left);
    try std.testing.expectEqual(@as(u8, 1), session.snapshot().queued);
}

test "DHT routing session: late failure cannot damage a reused table index" {
    const table = try test_table();
    defer std.testing.allocator.destroy(table);
    var session = test_session();
    var output: [256]u8 = undefined;
    const old = test_contact(1000, 1);
    _ = try table.admit(.{ .contact = old, .now_ms = 0 });
    try session.add(.{ .address = old.address, .id = old.id });
    _ = try session.take(.{ .now_ms = 0, .table = table, .output = &output });
    try table.remove(old);
    const replacement = test_contact(1000, 2);
    const admission = try table.admit(.{ .contact = replacement, .now_ms = 1 });
    try session.expire(1000, table);
    try std.testing.expectEqual(@as(u2, 0), table.entries[admission.added].failures);
}

test "DHT routing session: incumbent protocol errors consume the same two attempt budget" {
    const table = try test_table();
    defer std.testing.allocator.destroy(table);
    try fill_questionable(table);
    var session = test_session();
    var workspace: Workspace = .{};
    var output: [256]u8 = undefined;
    const now = routing.good_interval_ms + 1;
    const candidate = test_contact(2000, 140);
    try session.add(.{ .address = candidate.address, .id = candidate.id });
    const ping = (try session.take(.{ .now_ms = now, .table = table, .output = &output })).?;
    _ = try test_answer(&session, table, &workspace, ping, candidate.id, null, now);
    for (0..2) |_| {
        const probe = (try session.take(.{ .now_ms = now, .table = table, .output = &output })).?;
        const parsed = try message.envelope(probe.data, &workspace.nodes);
        const transaction_id = parsed.transaction[0..8].*;
        var reply: [256]u8 = undefined;
        var writer: Io.Writer = .fixed(&reply);
        try writer.writeAll("d1:eli203e3:bade1:t8:");
        try writer.writeAll(&transaction_id);
        try writer.writeAll("1:y1:ee");
        try std.testing.expect(try session.receive(.{
            .source = probe.address,
            .packet = writer.buffered(),
            .now_ms = now,
            .table = table,
        }, &workspace));
    }
    try std.testing.expect((try table.find(candidate.address)) != null);
    try std.testing.expectEqual(@as(u64, 0), session.snapshot().failed);
}

test "DHT routing session: fifteen minute maintenance sends prefix preserving target" {
    const table = try test_table();
    defer std.testing.allocator.destroy(table);
    const contact = test_contact(1000, 1);
    _ = try table.admit(.{ .contact = contact, .now_ms = 0 });
    var session = test_session();
    var workspace: Workspace = .{};
    var output: [256]u8 = undefined;
    const interval = routing.good_interval_ms;
    try std.testing.expect(!try session.maintain(.{
        .now_ms = interval - 1,
        .table = table,
        .random = @splat(7),
    }));
    try std.testing.expect(try session.maintain(.{
        .now_ms = interval,
        .table = table,
        .random = @splat(7),
    }));
    try std.testing.expect(!try session.maintain(.{
        .now_ms = interval,
        .table = table,
        .random = @splat(8),
    }));
    const ping = (try session.take(.{
        .now_ms = interval,
        .table = table,
        .output = &output,
    })).?;
    _ = try test_answer(&session, table, &workspace, ping, contact.id, null, interval);
    const find = (try session.take(.{
        .now_ms = interval + 1,
        .table = table,
        .output = &output,
    })).?;
    const parsed = try message.envelope(find.data, &workspace.nodes);
    const args = parsed.tree.get(parsed.tree.root_index, "a").?;
    const target_node = parsed.tree.get_node(parsed.tree.get(args, "target").?).?;
    const target = parsed.tree.bytes(target_node.data.string).?;
    const expected = try table.refresh_target(.{ .bucket_index = 0, .random = @splat(7) });
    try std.testing.expectEqualSlices(u8, &expected, target);
    try std.testing.expect(try test_answer(
        &session,
        table,
        &workspace,
        find,
        contact.id,
        &.{},
        interval + 2,
    ));
    try std.testing.expectEqual(interval + 2, table.buckets[0].last_changed_ms);
}

test "DHT routing session: failed maintenance respects cooldown then recovers a partition" {
    const table = try test_table();
    defer std.testing.allocator.destroy(table);
    const contact = test_contact(1000, 1);
    const admission = try table.admit(.{ .contact = contact, .now_ms = 0 });
    var session = test_session();
    var workspace: Workspace = .{};
    var output: [256]u8 = undefined;
    const now = routing.good_interval_ms;
    try std.testing.expect(try session.maintain(.{
        .now_ms = now,
        .table = table,
        .random = @splat(7),
    }));
    _ = try session.take(.{ .now_ms = now, .table = table, .output = &output });
    try session.expire(now + 1000, table);
    _ = try session.take(.{ .now_ms = now + 1000, .table = table, .output = &output });
    try session.expire(now + 2000, table);
    const failed_health = table.entries[admission.added].health(now + 2000);
    try std.testing.expectEqual(routing.Health.bad, failed_health);
    try std.testing.expect(!try session.maintain(.{
        .now_ms = now * 2,
        .table = table,
        .random = @splat(7),
    }));
    const retry_at = now * 2 + 2000;
    try std.testing.expect(try session.maintain(.{
        .now_ms = retry_at,
        .table = table,
        .random = @splat(7),
    }));
    const ping = (try session.take(.{
        .now_ms = retry_at,
        .table = table,
        .output = &output,
    })).?;
    _ = try test_answer(&session, table, &workspace, ping, contact.id, null, retry_at);
    const recovered_health = table.entries[admission.added].health(retry_at);
    try std.testing.expectEqual(routing.Health.good, recovered_health);
}

test "DHT routing session: maintenance referrals retain target and use XOR distance" {
    const table = try test_table();
    defer std.testing.allocator.destroy(table);
    const root = test_contact(1000, 1);
    _ = try table.admit(.{ .contact = root, .now_ms = 0 });
    var session = test_session();
    var workspace: Workspace = .{};
    var output: [256]u8 = undefined;
    const now = routing.good_interval_ms;
    _ = try session.maintain(.{ .now_ms = now, .table = table, .random = @splat(255) });
    const ping = (try session.take(.{ .now_ms = now, .table = table, .output = &output })).?;
    _ = try test_answer(&session, table, &workspace, ping, root.id, null, now);
    const find = (try session.take(.{ .now_ms = now, .table = table, .output = &output })).?;
    const referrals = [_]message.Contact{ test_contact(1001, 2), test_contact(1002, 254) };
    _ = try test_answer(&session, table, &workspace, find, root.id, &referrals, now);
    const nearest = (try session.take(.{ .now_ms = now, .table = table, .output = &output })).?;
    try std.testing.expect(nearest.address.eql(&referrals[1].address));
    _ = try test_answer(&session, table, &workspace, nearest, referrals[1].id, null, now);
    const next = (try session.take(.{ .now_ms = now, .table = table, .output = &output })).?;
    const parsed = try message.envelope(next.data, &workspace.nodes);
    const args = parsed.tree.get(parsed.tree.root_index, "a").?;
    const target = parsed.tree.get_node(parsed.tree.get(args, "target").?).?;
    const expected: [20]u8 = @splat(255);
    try std.testing.expectEqualSlices(u8, &expected, parsed.tree.bytes(target.data.string).?);
}

test "DHT routing session: caller buffers cannot overwrite retained routing state" {
    const table = try test_table();
    defer std.testing.allocator.destroy(table);
    var session = test_session();
    var workspace: Workspace = .{};
    try std.testing.expectError(error.BufferOverlap, session.take(.{
        .now_ms = 0,
        .table = table,
        .output = std.mem.asBytes(table)[0..256],
    }));
    try std.testing.expectError(error.BufferOverlap, session.take(.{
        .now_ms = 0,
        .table = table,
        .output = std.mem.asBytes(&session)[0..256],
    }));
    try std.testing.expectError(error.BufferOverlap, session.receive(.{
        .source = test_contact(1000, 1).address,
        .packet = std.mem.asBytes(table)[0..32],
        .now_ms = 0,
        .table = table,
    }, &workspace));
    const fake_workspace: *Workspace = @ptrCast(@alignCast(table));
    try std.testing.expectError(error.BufferOverlap, session.receive(.{
        .source = test_contact(1000, 1).address,
        .packet = "de",
        .now_ms = 0,
        .table = table,
    }, fake_workspace));
}

test "DHT routing session: incumbent probes never duplicate an active endpoint" {
    const table = try test_table();
    defer std.testing.allocator.destroy(table);
    try fill_questionable(table);
    var session = test_session();
    var workspace: Workspace = .{};
    var outputs: [3][256]u8 = undefined;
    const now = routing.good_interval_ms + 1;
    const first = test_contact(2000, 140);
    const second = test_contact(2001, 141);
    try session.add(.{ .address = first.address, .id = first.id });
    try session.add(.{ .address = second.address, .id = second.id });
    const a = (try session.take(.{ .now_ms = now, .table = table, .output = &outputs[0] })).?;
    const b = (try session.take(.{ .now_ms = now, .table = table, .output = &outputs[1] })).?;
    _ = try test_answer(&session, table, &workspace, a, first.id, null, now);
    _ = try test_answer(&session, table, &workspace, b, second.id, null, now);
    const probe = (try session.take(.{ .now_ms = now, .table = table, .output = &outputs[2] })).?;
    try std.testing.expect((try session.take(.{
        .now_ms = now,
        .table = table,
        .output = &outputs[0],
    })) == null);
    try std.testing.expectEqual(@as(u8, 1), session.snapshot().active);
    try session.send_failed(probe.address, now, table);
    try std.testing.expectEqual(@as(u8, 0), session.snapshot().active);
}

test "DHT routing session: bad endpoint restarts with a newly correlated identity" {
    const table = try test_table();
    defer std.testing.allocator.destroy(table);
    const old = test_contact(1000, 1);
    const replacement = test_contact(1000, 2);
    const initial = try table.admit(.{ .contact = old, .now_ms = 0 });
    var session = test_session();
    var workspace: Workspace = .{};
    var output: [256]u8 = undefined;
    try session.add(.{ .address = old.address, .id = old.id });
    for (0..2) |attempt| {
        const now: u64 = attempt * 1000;
        const ping = (try session.take(.{ .now_ms = now, .table = table, .output = &output })).?;
        try std.testing.expect(!try test_answer(
            &session,
            table,
            &workspace,
            ping,
            replacement.id,
            null,
            now,
        ));
        try session.expire(now + 1000, table);
    }
    try std.testing.expectEqual(routing.Health.bad, table.entries[initial.added].health(2000));
    const now = routing.good_interval_ms;
    try std.testing.expect(try session.maintain(.{
        .now_ms = now,
        .table = table,
        .random = @splat(7),
    }));
    const restarted = (try session.take(.{ .now_ms = now, .table = table, .output = &output })).?;
    try std.testing.expect(session.active[0].?.expected_id == null);
    try std.testing.expect(try test_answer(
        &session,
        table,
        &workspace,
        restarted,
        replacement.id,
        null,
        now,
    ));
    const stored = (try table.find(replacement.address)).?;
    try std.testing.expectEqualSlices(u8, &replacement.id, &(try table.contact_at(stored)).id);
    try std.testing.expectEqual(routing.Health.good, table.entries[stored].health(now));
    const find = (try session.take(.{ .now_ms = now, .table = table, .output = &output })).?;
    _ = try test_answer(&session, table, &workspace, find, replacement.id, &.{}, now);
    try std.testing.expectEqual(@as(u8, 0), session.snapshot().active);
}

test "DHT routing session: identity conflicts never replace good or questionable routes" {
    for ([_]u64{ 1, routing.good_interval_ms + 1 }) |now| {
        const table = try test_table();
        defer std.testing.allocator.destroy(table);
        const old = test_contact(1000, 1);
        const replacement = test_contact(2000, 1);
        _ = try table.admit(.{ .contact = old, .now_ms = 0 });
        var session = test_session();
        var workspace: Workspace = .{};
        var output: [256]u8 = undefined;
        try session.add(.{ .address = replacement.address, .id = replacement.id });
        const ping = (try session.take(.{ .now_ms = now, .table = table, .output = &output })).?;
        try std.testing.expect(try test_answer(
            &session,
            table,
            &workspace,
            ping,
            replacement.id,
            null,
            now,
        ));
        try std.testing.expect((try table.find(old.address)) != null);
        try std.testing.expect((try table.find(replacement.address)) == null);
        try std.testing.expectEqual(@as(u64, 1), session.snapshot().failed);
    }
}

test "DHT routing session: fresh response recovers a bad identity at another endpoint" {
    const table = try test_table();
    defer std.testing.allocator.destroy(table);
    const old = test_contact(1000, 1);
    const replacement = test_contact(2000, 1);
    const initial = try table.admit(.{ .contact = old, .now_ms = 0 });
    try table.note_failure(initial.added, 1);
    try table.note_failure(initial.added, 2);
    var session = test_session();
    var workspace: Workspace = .{};
    var output: [256]u8 = undefined;
    try session.add(.{ .address = replacement.address, .id = replacement.id });
    const ping = (try session.take(.{ .now_ms = 2, .table = table, .output = &output })).?;
    try std.testing.expect(try test_answer(
        &session,
        table,
        &workspace,
        ping,
        replacement.id,
        null,
        2,
    ));
    try std.testing.expect((try table.find(old.address)) == null);
    const index = (try table.find(replacement.address)).?;
    try std.testing.expectEqual(routing.Health.good, table.entries[index].health(2));
}

test "DHT routing session: combined conflict preserves every route if one remains live" {
    const table = try test_table();
    defer std.testing.allocator.destroy(table);
    const bad = test_contact(1000, 1);
    const good = test_contact(1001, 2);
    const first = try table.admit(.{ .contact = bad, .now_ms = 0 });
    _ = try table.admit(.{ .contact = good, .now_ms = 0 });
    try table.note_failure(first.added, 1);
    try table.note_failure(first.added, 2);
    var session = test_session();
    var workspace: Workspace = .{};
    var output: [256]u8 = undefined;
    try session.add(.{ .address = bad.address, .id = good.id });
    const ping = (try session.take(.{ .now_ms = 2, .table = table, .output = &output })).?;
    _ = try test_answer(&session, table, &workspace, ping, good.id, null, 2);
    try std.testing.expectEqualSlices(u8, &bad.id, &(try table.contact_at(first.added)).id);
    const second = (try table.find(good.address)).?;
    try std.testing.expectEqualSlices(u8, &good.id, &(try table.contact_at(second)).id);
    try std.testing.expectEqual(@as(u64, 1), session.snapshot().failed);
}

test "DHT identity observation requires correlated response and BEP42 before voting" {
    const table = try test_table();
    defer std.testing.allocator.destroy(table);
    var session = test_session();
    var workspace: Workspace = .{};
    var output: [256]u8 = undefined;
    const address = try Io.net.IpAddress.parseLiteral("9.1.2.3:6881");
    const id = identity.create(.{ .address = address, .random = @splat(7) });
    try session.add(.{ .address = address, .id = id });
    const outbound = (try session.take(.{ .now_ms = 0, .table = table, .output = &output })).?;
    var reply_buffer: [512]u8 = undefined;
    const reply = try test_reply(outbound, id, null, &reply_buffer);
    var packet: [512]u8 = undefined;
    const prefix = "d2:ip6:\x08\x08\x08\x08\x1a\xe1";
    @memcpy(packet[0..prefix.len], prefix);
    @memcpy(packet[prefix.len..][0 .. reply.len - 1], reply[1..]);
    const data = packet[0 .. prefix.len + reply.len - 1];
    try std.testing.expect(!try session.receive(.{
        .source = try Io.net.IpAddress.parseLiteral("11.1.2.3:6881"),
        .packet = data,
        .now_ms = 1,
        .table = table,
    }, &workspace));
    try std.testing.expectEqual(@as(u8, 0), session.evidence.count);
    try std.testing.expect(try session.receive(.{
        .source = address,
        .packet = data,
        .now_ms = 1,
        .table = table,
    }, &workspace));
    try std.testing.expectEqual(@as(u8, 1), session.evidence.count);
    try std.testing.expect(session.public_address == null);
    try std.testing.expect(!try session.receive(.{
        .source = address,
        .packet = data,
        .now_ms = 2,
        .table = table,
    }, &workspace));
    try std.testing.expectEqual(@as(u8, 1), session.evidence.count);
}
