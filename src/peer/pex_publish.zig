const std = @import("std");
const Io = std.Io;
const pex = @import("pex.zig");
const bencode = @import("../bencode.zig");

pub const contacts_max = 64;
pub const changes_max = pex.changes_max;
pub const interval_ms = 60000;
pub const Contact = struct { address: Io.net.IpAddress, flags: u8 = flag_connectable };
pub const flag_encryption: u8 = 0x01;
pub const flag_seed: u8 = 0x02;
pub const flag_utp: u8 = 0x04;
pub const flag_holepunch: u8 = 0x08;
pub const flag_connectable: u8 = 0x10;

pub const Link = struct {
    utp: bool = false,
    encrypted: bool = false,
    holepunch: bool = false,
};

pub fn link_flags(link: Link) u8 {
    var flags = flag_connectable;
    if (link.utp) flags |= flag_utp;
    if (link.encrypted) flags |= flag_encryption;
    if (link.holepunch) flags |= flag_holepunch;
    return flags;
}

pub fn set_flag(entry: *?Contact, flag: u8, enabled: bool) void {
    if (entry.*) |*contact| {
        if (enabled) contact.flags |= flag else contact.flags &= ~flag;
    }
}
pub fn Publication(comptime contacts_capacity: usize) type {
    return struct {
        pub const View = struct {
            entries: [contacts_capacity]?Contact = @splat(null),

            pub fn contains(self: View, address: Io.net.IpAddress) bool {
                return entries_contain(&self.entries, address);
            }
        };

        pub const Ready = struct {
            payload: []const u8,
            state: Publisher,

            pub fn sent(self: Ready, now_ms: i64) !Publisher {
                const prepared_ms = self.state.last_sent_ms orelse return error.InvalidDeadline;
                if (now_ms < 0 or prepared_ms < 0) return error.InvalidDeadline;
                if (now_ms < prepared_ms) return error.ClockWentBackwards;
                var next = self.state;
                next.last_sent_ms = now_ms;
                return next;
            }
        };

        pub const Publisher = struct {
            advertised: View = .{},
            last_sent_ms: ?i64 = null,

            pub fn due(self: *const Publisher, now_ms: i64) !bool {
                return publication_due(self.last_sent_ms, now_ms);
            }

            pub fn prepare(
                self: Publisher,
                snapshot: View,
                now_ms: i64,
                output: []u8,
            ) !?Ready {
                try validate_entries(&self.advertised.entries);
                try validate_entries(&snapshot.entries);
                if (!try publication_due(self.last_sent_ms, now_ms)) return null;
                var changes: Changes = .{};
                var next = self.advertised;
                changes.collect_dropped(&next.entries, &snapshot.entries);
                changes.collect_added(&next.entries, &snapshot.entries);
                if (changes.added_len == 0 and changes.dropped_len == 0) return null;
                const payload = try pex.encode(.{
                    .added = changes.added[0..changes.added_len],
                    .dropped = changes.dropped[0..changes.dropped_len],
                }, output);
                return .{
                    .payload = payload,
                    .state = .{ .advertised = next, .last_sent_ms = now_ms },
                };
            }
        };
    };
}

fn entries_contain(entries: []const ?Contact, address: Io.net.IpAddress) bool {
    for (entries) |entry| {
        if (entry) |contact| if (contact.address.eql(&address)) return true;
    }
    return false;
}

fn validate_entries(entries: []const ?Contact) !void {
    for (entries, 0..) |entry, index| {
        const contact = entry orelse continue;
        try pex.validate_address(contact.address);
        if (entries_contain(entries[0..index], contact.address)) return error.PexDuplicatePeer;
    }
}

fn publication_due(last_sent_ms: ?i64, now_ms: i64) !bool {
    if (now_ms < 0) return error.InvalidDeadline;
    const previous_ms = last_sent_ms orelse return true;
    if (previous_ms < 0) return error.InvalidDeadline;
    if (now_ms < previous_ms) return error.ClockWentBackwards;
    const elapsed_ms = std.math.sub(i64, now_ms, previous_ms) catch return error.TimerOverflow;
    return elapsed_ms >= interval_ms;
}

const Changes = struct {
    added: [changes_max]pex.Peer = undefined,
    dropped: [changes_max]pex.Peer = undefined,
    added_len: usize = 0,
    dropped_len: usize = 0,

    fn collect_dropped(self: *Changes, next: []?Contact, snapshot: []const ?Contact) void {
        for (next) |*entry| {
            if (self.dropped_len == changes_max) return;
            const contact = entry.* orelse continue;
            if (entries_contain(snapshot, contact.address)) continue;
            self.dropped[self.dropped_len] = peer_of(contact);
            self.dropped_len += 1;
            entry.* = null;
        }
    }

    fn collect_added(self: *Changes, next: []?Contact, snapshot: []const ?Contact) void {
        var free_index: usize = 0;
        for (snapshot) |entry| {
            if (self.added_len == changes_max) return;
            const contact = entry orelse continue;
            if (entries_contain(next, contact.address)) continue;
            while (free_index < next.len and next[free_index] != null) free_index += 1;
            if (free_index == next.len) return;
            next[free_index] = contact;
            self.added[self.added_len] = peer_of(contact);
            self.added_len += 1;
        }
    }
};

fn peer_of(contact: Contact) pex.Peer {
    return .{ .address = contact.address, .flags = contact.flags };
}

const default_publication = Publication(contacts_max);
pub const Snapshot = default_publication.View;
pub const Prepared = default_publication.Ready;
pub const State = default_publication.Publisher;
pub const swarm_contacts_max = 255;
pub const payload_bytes_max = 2 * changes_max * 19 + 128;
pub const SwarmPublication = Publication(swarm_contacts_max);

fn test_contact(text: []const u8, flags: u8) !Contact {
    return .{ .address = try Io.net.IpAddress.parseLiteral(text), .flags = flags };
}

fn test_snapshot(contacts: []const ?Contact) Snapshot {
    var snapshot: Snapshot = .{};
    @memcpy(snapshot.entries[0..contacts.len], contacts);
    return snapshot;
}

fn test_decode(payload: []const u8, nodes: []bencode.Node) !pex.Message {
    return pex.decode(payload, nodes, .{ .initial = false });
}

test "PEX publish: initial dual-family update owns snapshot and preserves contact flags" {
    const first = try test_contact("127.0.0.1:6881", 0x10);
    const second = try test_contact("[::1]:6882", 0x12);
    var snapshot = test_snapshot(&.{ first, second });
    const state: State = .{};
    var output: [512]u8 = undefined;
    var nodes: [32]bencode.Node = undefined;
    const prepared = (try state.prepare(snapshot, 0, &output)) orelse
        return error.TestUnexpectedResult;
    const decoded = try test_decode(prepared.payload, &nodes);
    try std.testing.expectEqual(@as(usize, 2), decoded.added_count());
    try std.testing.expectEqual(@as(usize, 0), decoded.dropped_count());
    try std.testing.expectEqual(@as(u8, 0x10), (try decoded.added[0].get(0)).flags);
    try std.testing.expectEqual(@as(u8, 0x12), (try decoded.added[1].get(0)).flags);
    try std.testing.expect((try decoded.added[0].get(0)).address.eql(&first.address));
    try std.testing.expect((try decoded.added[1].get(0)).address.eql(&second.address));
    try std.testing.expectEqual(@intFromPtr(&output), @intFromPtr(prepared.payload.ptr));
    snapshot.entries = @splat(null);
    try std.testing.expect(prepared.state.advertised.contains(first.address));
    try std.testing.expect(prepared.state.advertised.contains(second.address));
    try std.testing.expect(state.last_sent_ms == null);
}

fn test_indexed(index: usize, ipv6: bool) Contact {
    const port: u16 = @intCast(6000 + index);
    if (ipv6) {
        var bytes: [16]u8 = .{ 0x20, 0x01, 0x0d, 0xb8 } ++ @as([12]u8, @splat(0));
        bytes[15] = @intCast(index + 1);
        return .{ .address = .{ .ip6 = .{ .bytes = bytes, .port = port } }, .flags = 0x12 };
    }
    const bytes: [4]u8 = .{ 10, 0, @intCast(index / 200), @intCast(index % 200 + 1) };
    return .{ .address = .{ .ip4 = .{ .bytes = bytes, .port = port } }, .flags = 0x10 };
}

fn test_many(count: usize, offset: usize) Snapshot {
    var snapshot: Snapshot = .{};
    for (0..count) |index| snapshot.entries[index] = test_indexed(index + offset, index % 2 == 1);
    return snapshot;
}

fn expect_decoded(payload: []const u8, added: usize, dropped: usize, source: Snapshot) !void {
    var nodes: [32]bencode.Node = undefined;
    const decoded = try test_decode(payload, &nodes);
    try std.testing.expectEqual(added, decoded.added_count());
    try std.testing.expectEqual(dropped, decoded.dropped_count());
    for (decoded.added) |family| {
        for (0..family.count()) |index| {
            const peer = try family.get(index);
            try std.testing.expect(source.contains(peer.address));
            const expected: u8 = if (peer.address == .ip6) 0x12 else 0x10;
            try std.testing.expectEqual(expected, peer.flags);
        }
    }
}

test "PEX publish: sixty peers round trip as fifty added then ten after one minute" {
    const snapshot = test_many(60, 0);
    var output: [payload_bytes_max]u8 = undefined;
    const state: State = .{};
    const first = (try state.prepare(snapshot, 0, &output)).?;
    try expect_decoded(first.payload, changes_max, 0, snapshot);
    var sent = try first.sent(0);
    try std.testing.expect(try sent.prepare(snapshot, 1, &output) == null);
    try std.testing.expect(try sent.prepare(snapshot, interval_ms - 1, &output) == null);
    const second = (try sent.prepare(snapshot, interval_ms, &output)).?;
    try expect_decoded(second.payload, 10, 0, snapshot);
    sent = try second.sent(interval_ms);
    try expect_same_set(snapshot, sent.advertised);
    try std.testing.expect(try sent.prepare(snapshot, 3 * interval_ms, &output) == null);
    const drop_first = (try sent.prepare(.{}, 3 * interval_ms, &output)).?;
    try expect_decoded(drop_first.payload, 0, changes_max, .{});
    sent = try drop_first.sent(3 * interval_ms);
    try std.testing.expect(try sent.prepare(.{}, 4 * interval_ms - 1, &output) == null);
    const drop_second = (try sent.prepare(.{}, 4 * interval_ms, &output)).?;
    try expect_decoded(drop_second.payload, 0, 10, .{});
    sent = try drop_second.sent(4 * interval_ms);
    try std.testing.expect(try sent.prepare(.{}, 9 * interval_ms, &output) == null);
}

test "PEX publish: one message carries fifty added and fifty dropped dual-family peers" {
    const previous = test_many(changes_max, 0);
    const current = test_many(changes_max, 100);
    var output: [payload_bytes_max]u8 = undefined;
    const state: State = .{};
    const initial = try (try state.prepare(previous, 0, &output)).?.sent(0);
    const swapped = (try initial.prepare(current, interval_ms, &output)).?;
    try std.testing.expect(swapped.payload.len <= payload_bytes_max);
    try expect_decoded(swapped.payload, changes_max, changes_max, current);
    try expect_same_set(current, swapped.state.advertised);
    var nodes: [32]bencode.Node = undefined;
    const decoded = try test_decode(swapped.payload, &nodes);
    for (decoded.dropped) |family| {
        for (0..family.count()) |index| {
            try std.testing.expect(previous.contains((try family.get(index)).address));
        }
    }
    var small: [payload_bytes_max / 2]u8 = undefined;
    const truncated = initial.prepare(current, interval_ms, &small);
    try std.testing.expectError(error.BufferTooSmall, truncated);
}

test "PEX publish: libtorrent ut_pex flags combine transport encryption and holepunch" {
    try std.testing.expectEqual(@as(u8, 0x10), link_flags(.{}));
    try std.testing.expectEqual(@as(u8, 0x14), link_flags(.{ .utp = true }));
    try std.testing.expectEqual(@as(u8, 0x1d), link_flags(.{
        .utp = true,
        .encrypted = true,
        .holepunch = true,
    }));
    var entry: ?Contact = try test_contact("127.0.0.1:6881", link_flags(.{ .utp = true }));
    set_flag(&entry, flag_holepunch, true);
    try std.testing.expectEqual(@as(u8, 0x1c), entry.?.flags);
    set_flag(&entry, flag_holepunch, false);
    try std.testing.expectEqual(@as(u8, 0x14), entry.?.flags);
    var absent: ?Contact = null;
    set_flag(&absent, flag_holepunch, true);
    try std.testing.expect(absent == null);
}

test "PEX publish: virtual minute boundary batches replacement adds and drops" {
    const first = try test_contact("127.0.0.1:6881", 0x10);
    const second = try test_contact("[::1]:6882", 0x10);
    var output: [512]u8 = undefined;
    var nodes: [32]bencode.Node = undefined;
    var state: State = .{};
    const initial = test_snapshot(&.{ first, null });
    state = (try state.prepare(initial, 0, &output)).?.state;
    const replacement = test_snapshot(&.{ second, null });
    try std.testing.expect(try state.prepare(replacement, 59999, &output) == null);
    const prepared = (try state.prepare(replacement, 60000, &output)).?;
    const decoded = try test_decode(prepared.payload, &nodes);
    try std.testing.expectEqual(@as(usize, 1), decoded.added_count());
    try std.testing.expectEqual(@as(usize, 1), decoded.dropped_count());
    try std.testing.expect((try decoded.added[1].get(0)).address.eql(&second.address));
    try std.testing.expect((try decoded.dropped[0].get(0)).address.eql(&first.address));
    try std.testing.expectEqual(@as(?i64, 60000), prepared.state.last_sent_ms);
}

test "PEX publish: minute cadence starts when the complete network write succeeds" {
    const first = try test_contact("127.0.0.1:6881", 0x10);
    const second = try test_contact("127.0.0.2:6882", 0x10);
    var output: [512]u8 = undefined;
    const state: State = .{};
    const prepared = (try state.prepare(test_snapshot(&.{ first, null }), 0, &output)).?;
    const sent = try prepared.sent(15000);
    const replacement = test_snapshot(&.{ second, null });
    try std.testing.expect(try sent.prepare(replacement, 60000, &output) == null);
    try std.testing.expect(try sent.prepare(replacement, 74999, &output) == null);
    try std.testing.expect(try sent.prepare(replacement, 75000, &output) != null);
    try std.testing.expectEqual(@as(?i64, 15000), sent.last_sent_ms);
    try std.testing.expect(state.last_sent_ms == null);
}

test "PEX publish: failed completion clock validation leaves prepared state uncommitted" {
    const contact = try test_contact("127.0.0.1:6881", 0x10);
    var output: [512]u8 = undefined;
    const state: State = .{};
    const prepared = (try state.prepare(test_snapshot(&.{ contact, null }), 10, &output)).?;
    const before = prepared.state;
    try std.testing.expectError(error.InvalidDeadline, prepared.sent(-1));
    try std.testing.expectError(error.ClockWentBackwards, prepared.sent(9));
    try std.testing.expectEqualDeep(before, prepared.state);
    try std.testing.expect(state.last_sent_ms == null);
    const invalid = Prepared{ .payload = &.{}, .state = .{} };
    try std.testing.expectError(error.InvalidDeadline, invalid.sent(0));
}

test "PEX publish: transient reconnects and reordered slots do not repeat announcements" {
    const first = try test_contact("127.0.0.1:6881", 0x10);
    const second = try test_contact("127.0.0.2:6882", 0x10);
    var output: [512]u8 = undefined;
    const empty: Snapshot = .{};
    var state: State = .{};
    try std.testing.expect(try state.prepare(empty, 0, &output) == null);
    const initial = test_snapshot(&.{ first, second });
    state = (try state.prepare(initial, 1, &output)).?.state;
    try std.testing.expect(try state.prepare(empty, 30000, &output) == null);
    const reordered = test_snapshot(&.{ second, first });
    try std.testing.expect(try state.prepare(reordered, 60001, &output) == null);
    try std.testing.expectEqual(@as(?i64, 1), state.last_sent_ms);
    var changed_flags = initial;
    changed_flags.entries[0].?.flags = 0xff;
    try std.testing.expect(try state.prepare(changed_flags, 60001, &output) == null);
}

test "PEX publish: final disconnection emits a drop without requiring new additions" {
    const first = try test_contact("127.0.0.1:6881", 0x10);
    var output: [512]u8 = undefined;
    var nodes: [32]bencode.Node = undefined;
    var state: State = .{};
    state = (try state.prepare(test_snapshot(&.{ first, null }), 0, &output)).?.state;
    const prepared = (try state.prepare(.{}, 60000, &output)).?;
    const decoded = try test_decode(prepared.payload, &nodes);
    try std.testing.expectEqual(@as(usize, 0), decoded.added_count());
    try std.testing.expectEqual(@as(usize, 1), decoded.dropped_count());
    try std.testing.expect((try decoded.dropped[0].get(0)).address.eql(&first.address));
    state = prepared.state;
    try std.testing.expect(try state.prepare(.{}, 120000, &output) == null);
}

test "PEX publish: encoding failure and uncommitted send keep previous state retryable" {
    const contact = try test_contact("127.0.0.1:6881", 0x10);
    const snapshot = test_snapshot(&.{ contact, null });
    const state: State = .{};
    var small: [1]u8 = undefined;
    var first_output: [512]u8 = undefined;
    var second_output: [512]u8 = undefined;
    try std.testing.expectError(error.BufferTooSmall, state.prepare(snapshot, 1, &small));
    const first = (try state.prepare(snapshot, 1, &first_output)).?;
    const retry = (try state.prepare(snapshot, 1, &second_output)).?;
    try std.testing.expectEqualStrings(first.payload, retry.payload);
    try std.testing.expectEqualDeep(State{}, state);
}

test "PEX publish: invalid snapshots and hostile clock values fail before state changes" {
    const first = try test_contact("127.0.0.1:6881", 0x10);
    var output: [512]u8 = undefined;
    const state: State = .{};
    try std.testing.expectError(error.PexDuplicatePeer, state.prepare(
        test_snapshot(&.{ first, first }),
        0,
        &output,
    ));
    try std.testing.expectError(error.PexInvalidAddress, state.prepare(
        test_snapshot(&.{ .{ .address = .{ .ip4 = .loopback(0) } }, null }),
        0,
        &output,
    ));
    try std.testing.expectError(error.InvalidDeadline, state.prepare(.{}, -1, &output));
    const started = State{ .last_sent_ms = 10 };
    try std.testing.expectError(error.ClockWentBackwards, started.prepare(.{}, 9, &output));
    const invalid = State{ .last_sent_ms = -1 };
    try std.testing.expectError(error.InvalidDeadline, invalid.prepare(.{}, 0, &output));
    const snapshot = test_snapshot(&.{ first, null });
    const latest = (try state.prepare(snapshot, std.math.maxInt(i64), &output)).?;
    try std.testing.expectEqual(@as(?i64, std.math.maxInt(i64)), latest.state.last_sent_ms);
}

test "PEX publish: fuzz bounded virtual lifecycles preserve encoded endpoint deltas" {
    try std.testing.fuzz({}, fuzz_lifecycle, .{});
}

fn fuzz_lifecycle(_: void, smith: *std.testing.Smith) !void {
    const contacts = [_]Contact{
        try test_contact("127.0.0.1:6881", 0x10),
        try test_contact("127.0.0.2:6882", 0x12),
        try test_contact("[::1]:6883", 0x10),
        try test_contact("[2001:db8::1]:6884", 0x10),
    };
    var state: State = .{};
    var now_ms: i64 = 0;
    var output: [512]u8 = undefined;
    var nodes: [32]bencode.Node = undefined;
    for (0..64) |_| {
        now_ms += @intCast(smith.index(interval_ms + 1));
        const first = smith.index(contacts.len);
        const second = (first + 1 + smith.index(contacts.len - 1)) % contacts.len;
        var snapshot: Snapshot = .{};
        if (smith.value(bool)) snapshot.entries[0] = contacts[first];
        if (smith.value(bool)) snapshot.entries[1] = contacts[second];
        const prepared = (try state.prepare(snapshot, now_ms, &output)) orelse continue;
        if (state.last_sent_ms) |previous| try std.testing.expect(now_ms - previous >= interval_ms);
        const decoded = try test_decode(prepared.payload, &nodes);
        try verify_changes(decoded.added, snapshot, state.advertised);
        try verify_changes(decoded.dropped, state.advertised, snapshot);
        try expect_same_set(snapshot, prepared.state.advertised);
        if (smith.value(bool)) continue;
        now_ms += @intCast(smith.index(30001));
        state = try prepared.sent(now_ms);
    }
}

fn expect_same_set(expected: Snapshot, actual: Snapshot) !void {
    var expected_count: usize = 0;
    for (expected.entries) |entry| {
        const contact = entry orelse continue;
        expected_count += 1;
        try std.testing.expect(actual.contains(contact.address));
    }
    var actual_count: usize = 0;
    for (actual.entries) |entry| actual_count += @intFromBool(entry != null);
    try std.testing.expectEqual(expected_count, actual_count);
}

fn verify_changes(actual: [2]pex.Contacts, current: Snapshot, previous: Snapshot) !void {
    var expected_count: usize = 0;
    for (current.entries) |entry| {
        const contact = entry orelse continue;
        if (previous.contains(contact.address)) continue;
        expected_count += 1;
        var matches: usize = 0;
        for (actual) |family| {
            for (0..family.count()) |index| {
                const peer = try family.get(index);
                if (peer.address.eql(&contact.address)) matches += 1;
            }
        }
        try std.testing.expectEqual(@as(usize, 1), matches);
    }
    try std.testing.expectEqual(expected_count, actual[0].count() + actual[1].count());
}
