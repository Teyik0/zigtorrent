const std = @import("std");
const Io = std.Io;
const wire = @import("message.zig");

pub const transfers_max = 16;
pub const transfers_capacity_max = 65536;
pub const interfaces_max = 16;
pub const hashes_per_transfer_max = 2;
pub const announce_interval_ms: u64 = 300000;
pub const announce_spacing_ms: u64 = 60000;
pub const Privacy = enum { unknown, public, private };
pub const Access = struct {
    enabled: bool = true,
    proxy_active: bool = false,
    bind_restricted: bool = false,

    pub fn allowed(self: Access) bool {
        return self.enabled and !self.proxy_active and !self.bind_restricted;
    }
};

pub const Network = struct {
    address: Io.net.IpAddress,
    prefix_bits: u8,

    pub fn validate(self: Network) !void {
        const bits_max: u8 = if (self.address == .ip4) 32 else 128;
        if (self.prefix_bits == 0 or self.prefix_bits > bits_max)
            return error.InvalidLsdNetwork;
        if (!unicast(self.address)) return error.InvalidLsdNetwork;
        if (self.address == .ip6 and self.address.ip6.interface.index == 0)
            return error.LsdInterfaceRequired;
    }

    pub fn allows(self: Network, source: Io.net.IpAddress) bool {
        self.validate() catch return false;
        if (std.meta.activeTag(self.address) != std.meta.activeTag(source)) return false;
        if (!unicast(source)) return false;
        const local = address_bytes(&self.address);
        const remote = address_bytes(&source);
        const bytes_full = self.prefix_bits / 8;
        if (!std.mem.eql(u8, local[0..bytes_full], remote[0..bytes_full])) return false;
        const remainder: u3 = @intCast(self.prefix_bits % 8);
        if (remainder != 0) {
            const mask = @as(u8, 0xff) << @as(u3, @intCast(8 - @as(u4, remainder)));
            if (local[bytes_full] & mask != remote[bytes_full] & mask) return false;
        }
        if (source == .ip4 and self.prefix_bits <= 30) {
            const value = std.mem.readInt(u32, &source.ip4.bytes, .big);
            const host_mask = @as(u32, std.math.maxInt(u32)) >> @as(u5, @intCast(self.prefix_bits));
            if (value & host_mask == 0 or value & host_mask == host_mask) return false;
        }
        if (source == .ip6 and source.ip6.bytes[0] == 0xfe and
            source.ip6.bytes[1] & 0xc0 == 0x80)
        {
            if (source.ip6.interface.index != self.address.ip6.interface.index) return false;
        }
        return true;
    }
};

fn address_bytes(address: *const Io.net.IpAddress) []const u8 {
    return switch (address.*) {
        .ip4 => &address.ip4.bytes,
        .ip6 => &address.ip6.bytes,
    };
}

fn unicast(address: Io.net.IpAddress) bool {
    return switch (address) {
        .ip4 => |value| value.bytes[0] != 0 and value.bytes[0] < 224,
        .ip6 => |value| value.bytes[0] != 0xff and
            !std.mem.allEqual(u8, &value.bytes, 0) and
            !(std.mem.allEqual(u8, value.bytes[0..10], 0) and
                value.bytes[10] == 0xff and value.bytes[11] == 0xff),
    };
}

pub const Transfer = struct {
    handle: u32,
    port: u16,
    privacy: Privacy,
    active: bool = true,
    listen_address: ?Io.net.IpAddress = null,
    hashes: []const [20]u8,
};
pub const Record = struct {
    handle: u32 = 0,
    port: u16 = 0,
    privacy: Privacy = .unknown,
    active: bool = false,
    listen_address: ?Io.net.IpAddress = null,
    hashes: [hashes_per_transfer_max][20]u8 = undefined,
    hashes_len: u8 = 0,
    announced_ms: [interfaces_max]?u64 = @splat(null),

    fn due(self: *const Record, interface_index: u8, now_ms: u64, interval_ms: u64) !bool {
        const previous = self.announced_ms[interface_index] orelse return true;
        if (now_ms < previous) return error.LsdClockWentBack;
        return now_ms - previous >= interval_ms;
    }

    fn eligible(self: *const Record) bool {
        return self.handle != 0 and self.active and self.privacy == .public;
    }

    fn announces_on(self: *const Record, network: ?Network) bool {
        if (!self.eligible() or self.port == 0) return false;
        const bound = self.listen_address orelse return true;
        const local = network orelse return true;
        if (std.meta.activeTag(bound) != std.meta.activeTag(local.address)) return false;
        if (bound == .ip6 and bound.ip6.interface.index != 0 and
            bound.ip6.interface.index != local.address.ip6.interface.index) return false;
        const bytes = address_bytes(&bound);
        return std.mem.allEqual(u8, bytes, 0) or
            std.mem.eql(u8, bytes, address_bytes(&local.address));
    }
};
const Schedule = struct { attempted_ms: ?u64 = null, cursor: u32 = 0 };
pub const Outbound = struct { port: u16, hashes: []const [20]u8 };
pub const Contact = struct { handle: u32, address: Io.net.IpAddress };
pub const Next = struct { interface_index: u8, now_ms: u64, network: ?Network = null };
pub const Incoming = struct {
    network: Network,
    source: Io.net.IpAddress,
    announce: wire.Announce,
};

pub const Registry = struct {
    access: Access = .{},
    interval_ms: u64 = announce_interval_ms,
    records: [transfers_max]Record = @splat(.{}),
    external: []Record = &.{},
    used: usize = 0,
    schedules: [interfaces_max]Schedule = @splat(.{}),
    cookie: [wire.cookie_bytes_max]u8 = undefined,
    cookie_len: u8 = 0,

    pub fn init(cookie: []const u8) !Registry {
        if (cookie.len == 0 or cookie.len > wire.cookie_bytes_max)
            return error.InvalidLsdCookie;
        for (cookie) |byte| if (byte < 0x21 or byte > 0x7e) return error.InvalidLsdCookie;
        var self: Registry = .{};
        @memcpy(self.cookie[0..cookie.len], cookie);
        self.cookie_len = @intCast(cookie.len);
        return self;
    }

    pub fn attach(self: *Registry, external: []Record) void {
        std.debug.assert(external.len <= transfers_capacity_max);
        self.external = external;
        self.used = 0;
    }

    pub fn capacity(self: *const Registry) usize {
        return if (self.external.len != 0) self.external.len else transfers_max;
    }

    fn slots(self: *Registry) []Record {
        return if (self.external.len != 0) self.external else &self.records;
    }

    fn all(self: *Registry) []Record {
        return self.slots()[0..self.used];
    }

    fn all_const(self: *const Registry) []const Record {
        const records = if (self.external.len != 0) self.external else &self.records;
        return records[0..self.used];
    }

    pub fn update(self: *Registry, transfer: Transfer) !void {
        try validate_transfer(transfer);
        var free: ?usize = null;
        var found: ?usize = null;
        for (self.all(), 0..) |*record, index| {
            if (record.handle == transfer.handle) found = index;
            if (record.handle == 0 and free == null) free = index;
        }
        const index = found orelse free orelse self.extend() orelse
            return error.TooManyLsdTransfers;
        const old = &self.all()[index];
        const unchanged = old.handle == transfer.handle and old.port == transfer.port and
            same_listener(old.listen_address, transfer.listen_address) and
            old.privacy == transfer.privacy and
            old.active == transfer.active and old.hashes_len == transfer.hashes.len and
            std.mem.eql(
                u8,
                std.mem.sliceAsBytes(old.hashes[0..old.hashes_len]),
                std.mem.sliceAsBytes(transfer.hashes),
            );
        if (unchanged) return;
        var replacement: Record = .{
            .handle = transfer.handle,
            .port = transfer.port,
            .privacy = transfer.privacy,
            .active = transfer.active,
            .listen_address = transfer.listen_address,
            .hashes_len = @intCast(transfer.hashes.len),
        };
        @memcpy(replacement.hashes[0..transfer.hashes.len], transfer.hashes);
        self.all()[index] = replacement;
    }

    fn extend(self: *Registry) ?usize {
        if (self.used == self.capacity()) return null;
        self.slots()[self.used] = .{};
        self.used += 1;
        return self.used - 1;
    }

    pub fn remove(self: *Registry, handle: u32) bool {
        if (handle == 0) return false;
        for (self.all()) |*record| {
            if (record.handle != handle) continue;
            record.* = .{};
            return true;
        }
        return false;
    }

    pub fn next(self: *Registry, options: Next, output: [][20]u8) !?Outbound {
        if (options.interface_index >= interfaces_max) return error.InvalidLsdInterface;
        if (options.network) |network| try network.validate();
        if (overlaps(std.mem.asBytes(self), std.mem.sliceAsBytes(output)))
            return error.OverlappingBuffers;
        if (!self.access.allowed()) return null;
        const schedule = &self.schedules[options.interface_index];
        if (schedule.attempted_ms) |previous| {
            if (options.now_ms < previous) return error.LsdClockWentBack;
            if (options.now_ms - previous < announce_spacing_ms) return null;
        }
        const records = self.all();
        for (0..records.len) |offset| {
            const index = (schedule.cursor + offset) % records.len;
            const record = &records[index];
            if (!record.announces_on(options.network)) continue;
            if (!try record.due(options.interface_index, options.now_ms, self.interval_ms))
                continue;
            const group = try self.collect_group(.{
                .first = index,
                .network = options.network,
                .interface_index = options.interface_index,
                .now_ms = options.now_ms,
            }, output);
            schedule.attempted_ms = options.now_ms;
            schedule.cursor = @intCast((group.last + 1) % records.len);
            return .{ .port = record.port, .hashes = output[0..group.count] };
        }
        return null;
    }

    const GroupRequest = struct {
        first: usize,
        network: ?Network,
        interface_index: u8,
        now_ms: u64,
    };

    const Group = struct { count: usize, last: usize };

    fn collect_group(self: *Registry, request: GroupRequest, output: [][20]u8) !Group {
        const records = self.all();
        const port = records[request.first].port;
        const hashes_max = @min(output.len, wire.hashes_max);
        var result: Group = .{ .count = 0, .last = request.first };
        for (0..records.len) |offset| {
            const index = (request.first + offset) % records.len;
            const record = &records[index];
            if (!record.announces_on(request.network) or record.port != port) continue;
            if (!try record.due(request.interface_index, request.now_ms, self.interval_ms))
                continue;
            const added = unique_hashes(record, output[0..result.count]);
            if (result.count + added > hashes_max) break;
            for (record.hashes[0..record.hashes_len]) |hash| {
                if (contains_hash(output[0..result.count], hash)) continue;
                output[result.count] = hash;
                result.count += 1;
            }
            record.announced_ms[request.interface_index] = request.now_ms;
            result.last = index;
        }
        if (result.count == 0) return error.BufferTooSmall;
        return result;
    }

    pub fn contacts(self: *const Registry, incoming: Incoming, output: []Contact) ![]Contact {
        if (overlaps(std.mem.asBytes(self), std.mem.sliceAsBytes(output)))
            return error.OverlappingBuffers;
        if (!self.access.allowed()) return output[0..0];
        const announce = incoming.announce;
        if (announce.port == 0 or announce.info_hashes.len == 0 or
            announce.info_hashes.len > wire.hashes_max)
            return error.InvalidLsdAnnounce;
        const source_ip4 = incoming.source == .ip4;
        if (announce.family != (if (source_ip4) wire.Family.ip4 else wire.Family.ip6))
            return output[0..0];
        if (!incoming.network.allows(incoming.source)) return output[0..0];
        if (announce.cookie) |cookie| {
            if (cookie.len > wire.cookie_bytes_max) return error.InvalidLsdCookie;
            if (std.mem.eql(u8, cookie, self.cookie[0..self.cookie_len])) return output[0..0];
        }
        const local_address = address_bytes(&incoming.network.address);
        if (std.mem.eql(u8, local_address, address_bytes(&incoming.source))) {
            for (self.all_const()) |*record| {
                if (record.handle != 0 and record.active and record.port == announce.port)
                    return output[0..0];
            }
        }
        var count: usize = 0;
        for (self.all_const()) |*record| {
            if (record.eligible() and record_matches(record, announce.info_hashes)) count += 1;
        }
        if (count > output.len) return error.BufferTooSmall;
        var address = incoming.source;
        address.setPort(announce.port);
        count = 0;
        for (self.all_const()) |*record| {
            if (!record.eligible() or !record_matches(record, announce.info_hashes)) continue;
            output[count] = .{ .handle = record.handle, .address = address };
            count += 1;
        }
        return output[0..count];
    }
};

fn unique_hashes(record: *const Record, collected: []const [20]u8) usize {
    var count: usize = 0;
    for (record.hashes[0..record.hashes_len]) |hash| {
        if (!contains_hash(collected, hash)) count += 1;
    }
    return count;
}

fn contains_hash(collected: []const [20]u8, hash: [20]u8) bool {
    for (collected) |previous| if (std.mem.eql(u8, &previous, &hash)) return true;
    return false;
}

fn record_matches(record: *const Record, hashes: []const [20]u8) bool {
    for (record.hashes[0..record.hashes_len]) |wanted| {
        for (hashes) |candidate| {
            if (std.mem.eql(u8, &wanted, &candidate)) return true;
        }
    }
    return false;
}

fn validate_transfer(transfer: Transfer) !void {
    if (transfer.handle == 0) return error.InvalidHandle;
    if (transfer.hashes.len > hashes_per_transfer_max) return error.TooManyLsdHashes;
    if (transfer.privacy == .public and transfer.hashes.len == 0)
        return error.InvalidLsdAnnounce;
    if (transfer.listen_address) |address| {
        if (address.getPort() != transfer.port or
            (!unicast(address) and !std.mem.allEqual(u8, address_bytes(&address), 0)))
            return error.InvalidLsdAnnounce;
    }
}

fn same_listener(first: ?Io.net.IpAddress, second: ?Io.net.IpAddress) bool {
    if (first) |address| {
        const other = second orelse return false;
        return same_address(address, other);
    }
    return second == null;
}

pub fn same_address(first: Io.net.IpAddress, second: Io.net.IpAddress) bool {
    return first.eql(&second) and (first == .ip4 or
        first.ip6.interface.index == second.ip6.interface.index);
}

fn overlaps(first: []const u8, second: []const u8) bool {
    if (first.len == 0 or second.len == 0) return false;
    const a = @intFromPtr(first.ptr);
    const b = @intFromPtr(second.ptr);
    return if (a <= b) b - a < first.len else a - b < second.len;
}

fn test_transfer(handle: u32, port: u16) Transfer {
    return .{ .handle = handle, .port = port, .privacy = .public, .hashes = &.{@splat(1)} };
}

fn ip4(bytes: [4]u8, port: u16) Io.net.IpAddress {
    return .{ .ip4 = .{ .bytes = bytes, .port = port } };
}

test "LSD policy: each interface announces only listeners bound there or to its wildcard" {
    var registry = try Registry.init("interface-bound-listeners");
    const loopback: Network = .{ .address = ip4(.{ 127, 0, 0, 1 }, 0), .prefix_bits = 8 };
    const lan: Network = .{ .address = ip4(.{ 10, 0, 0, 1 }, 0), .prefix_bits = 24 };
    var first = test_transfer(1, 50000);
    first.listen_address = ip4(.{ 127, 0, 0, 1 }, 50000);
    var second = test_transfer(2, 50000);
    second.listen_address = ip4(.{ 10, 0, 0, 1 }, 50000);
    second.hashes = &.{@splat(2)};
    var wildcard = test_transfer(3, 50000);
    wildcard.listen_address = ip4(.{ 0, 0, 0, 0 }, 50000);
    wildcard.hashes = &.{@splat(3)};
    try registry.update(first);
    try registry.update(second);
    try registry.update(wildcard);
    var hashes: [10][20]u8 = undefined;
    const local = (try registry.next(.{
        .interface_index = 0,
        .now_ms = 0,
        .network = loopback,
    }, &hashes)).?;
    try std.testing.expectEqual(@as(usize, 2), local.hashes.len);
    try std.testing.expectEqual(@as(u8, 1), local.hashes[0][0]);
    try std.testing.expectEqual(@as(u8, 3), local.hashes[1][0]);
    const remote = (try registry.next(.{
        .interface_index = 1,
        .now_ms = 0,
        .network = lan,
    }, &hashes)).?;
    try std.testing.expectEqual(@as(usize, 2), remote.hashes.len);
    try std.testing.expectEqual(@as(u8, 2), remote.hashes[0][0]);
    try std.testing.expectEqual(@as(u8, 3), remote.hashes[1][0]);
    try std.testing.expect(try registry.next(.{
        .interface_index = 1,
        .now_ms = 60000,
        .network = lan,
    }, &hashes) == null);
    first.listen_address = ip4(.{ 127, 0, 0, 1 }, 50001);
    try std.testing.expectError(error.InvalidLsdAnnounce, registry.update(first));
}

test "LSD policy: IPv4 contacts stay within the actual unicast subnet" {
    var network: Network = .{ .address = ip4(.{ 10, 2, 3, 129 }, 0), .prefix_bits = 25 };
    try network.validate();
    try std.testing.expect(network.allows(ip4(.{ 10, 2, 3, 130 }, 9)));
    for ([_][4]u8{
        .{ 10, 2, 3, 127 }, .{ 10, 2, 3, 128 }, .{ 10, 2, 3, 255 },
        .{ 10, 2, 4, 130 }, .{ 0, 2, 3, 130 },  .{ 239, 192, 152, 143 },
    }) |bytes| try std.testing.expect(!network.allows(ip4(bytes, 9)));
    network.prefix_bits = 31;
    try std.testing.expect(network.allows(ip4(.{ 10, 2, 3, 128 }, 9)));
    try std.testing.expect(network.allows(ip4(.{ 10, 2, 3, 129 }, 9)));
    network.prefix_bits = 32;
    try std.testing.expect(network.allows(network.address));
    try std.testing.expect(!network.allows(ip4(.{ 10, 2, 3, 128 }, 9)));
    for ([_]u8{ 0, 33 }) |bits| {
        network.prefix_bits = bits;
        try std.testing.expectError(error.InvalidLsdNetwork, network.validate());
        try std.testing.expect(!network.allows(network.address));
    }
}

test "LSD policy: IPv6 prefix and link-local scope exclude other interfaces" {
    var local: Io.net.IpAddress = .{ .ip6 = .loopback(0) };
    local.ip6.bytes[0] = 0xfe;
    local.ip6.bytes[1] = 0x80;
    local.ip6.interface.index = 2;
    var network: Network = .{ .address = local, .prefix_bits = 64 };
    var remote = local;
    remote.ip6.bytes[15] = 3;
    try std.testing.expect(network.allows(remote));
    remote.ip6.interface.index = 3;
    try std.testing.expect(!network.allows(remote));
    remote.ip6.interface.index = 0;
    try std.testing.expect(!network.allows(remote));
    remote = local;
    remote.ip6.bytes[7] ^= 1;
    try std.testing.expect(!network.allows(remote));
    try std.testing.expect(!network.allows(.{ .ip6 = .unspecified(0) }));
    remote.ip6.bytes[0] = 0xff;
    try std.testing.expect(!network.allows(remote));
    network.address.ip6.interface.index = 0;
    try std.testing.expectError(error.LsdInterfaceRequired, network.validate());
    network.address = local;
    network.prefix_bits = 129;
    try std.testing.expectError(error.InvalidLsdNetwork, network.validate());
}

test "LSD policy: five ports rotate once per minute and refresh every five minutes" {
    const rotated_transfers = announce_interval_ms / announce_spacing_ms;
    var registry = try Registry.init("self-cookie");
    for (0..rotated_transfers) |index|
        try registry.update(test_transfer(@intCast(index + 1), @intCast(43000 + index)));
    var hashes: [10][20]u8 = undefined;
    for (0..rotated_transfers) |index| {
        const now = index * announce_spacing_ms;
        const value = (try registry.next(.{ .interface_index = 0, .now_ms = now }, &hashes)).?;
        try std.testing.expectEqual(@as(u16, @intCast(43000 + index)), value.port);
        try std.testing.expectEqual(@as(usize, 1), value.hashes.len);
        try std.testing.expect(try registry.next(.{
            .interface_index = 0,
            .now_ms = now + announce_spacing_ms - 1,
        }, &hashes) == null);
    }
    const next = (try registry.next(.{
        .interface_index = 0,
        .now_ms = announce_interval_ms,
    }, &hashes)).?;
    try std.testing.expectEqual(@as(u16, 43000), next.port);
    const other = (try registry.next(.{ .interface_index = 1, .now_ms = 0 }, &hashes)).?;
    try std.testing.expectEqual(@as(u16, 43000), other.port);
    try std.testing.expectError(error.LsdClockWentBack, registry.next(.{
        .interface_index = 0,
        .now_ms = announce_interval_ms - 1,
    }, &hashes));
}

test "LSD policy: unchanged registrations and replacements cannot reset the rate gate" {
    var registry = try Registry.init("self-cookie");
    try registry.update(test_transfer(1, 43000));
    var hashes: [10][20]u8 = undefined;
    _ = (try registry.next(.{ .interface_index = 0, .now_ms = 0 }, &hashes)).?;
    try registry.update(test_transfer(1, 43000));
    try std.testing.expect(try registry.next(.{
        .interface_index = 0,
        .now_ms = announce_spacing_ms,
    }, &hashes) == null);
    try std.testing.expect(registry.remove(1));
    try std.testing.expect(!registry.remove(0));
    try registry.update(test_transfer(2, 44000));
    try std.testing.expect(try registry.next(.{
        .interface_index = 0,
        .now_ms = announce_spacing_ms - 1,
    }, &hashes) == null);
    _ = (try registry.next(.{ .interface_index = 0, .now_ms = announce_spacing_ms }, &hashes)).?;
    try std.testing.expectError(error.InvalidLsdInterface, registry.next(.{
        .interface_index = interfaces_max,
        .now_ms = 0,
    }, &hashes));
}

test "LSD policy: shared ports batch distinct v1 and truncated v2 identities transactionally" {
    var registry = try Registry.init("self-cookie");
    const identities: [2][20]u8 = .{ @splat(1), @splat(2) };
    var transfer = test_transfer(1, 43000);
    transfer.hashes = &identities;
    try registry.update(transfer);
    try registry.update(test_transfer(2, 43000));
    var too_small: [1][20]u8 = .{@splat(0xaa)};
    try std.testing.expectError(error.BufferTooSmall, registry.next(.{
        .interface_index = 0,
        .now_ms = 0,
    }, &too_small));
    try std.testing.expect(std.mem.allEqual(u8, &too_small[0], 0xaa));
    try std.testing.expect(registry.schedules[0].attempted_ms == null);
    var hashes: [10][20]u8 = undefined;
    const result = (try registry.next(.{ .interface_index = 0, .now_ms = 0 }, &hashes)).?;
    try std.testing.expectEqual(@as(usize, 2), result.hashes.len);
    try std.testing.expectEqualSlices(
        u8,
        std.mem.sliceAsBytes(&identities),
        std.mem.sliceAsBytes(result.hashes),
    );
    const alias: *[1][20]u8 = @ptrCast(&registry);
    try std.testing.expectError(error.OverlappingBuffers, registry.next(.{
        .interface_index = 1,
        .now_ms = 0,
    }, alias));
}

test "LSD policy: contacts use UDP origin IP and announced TCP port once per handle" {
    var registry = try Registry.init("self-cookie");
    for (0..transfers_max) |index|
        try registry.update(test_transfer(@intCast(index + 1), @intCast(43000 + index)));
    const incoming: Incoming = .{
        .network = .{ .address = ip4(.{ 10, 0, 0, 1 }, 0), .prefix_bits = 24 },
        .source = ip4(.{ 10, 0, 0, 2 }, 9876),
        .announce = .{ .family = .ip4, .port = 62000, .info_hashes = &.{ @splat(1), @splat(1) } },
    };
    var contacts: [transfers_max]Contact = undefined;
    const result = try registry.contacts(incoming, &contacts);
    try std.testing.expectEqual(@as(usize, transfers_max), result.len);
    for (result, 0..) |contact, index| {
        try std.testing.expectEqual(@as(u32, @intCast(index + 1)), contact.handle);
        try std.testing.expect(contact.address.eql(&ip4(.{ 10, 0, 0, 2 }, 62000)));
    }
    var small: [1]Contact = .{.{ .handle = 999, .address = ip4(.{ 1, 2, 3, 4 }, 7) }};
    try std.testing.expectError(error.BufferTooSmall, registry.contacts(incoming, &small));
    try std.testing.expectEqual(@as(u32, 999), small[0].handle);
    const alias: *[1]Contact = @ptrCast(&registry);
    try std.testing.expectError(error.OverlappingBuffers, registry.contacts(incoming, alias));
}

test "LSD policy: private unknown paused proxy bind and disabled sessions do not discover" {
    var registry = try Registry.init("self-cookie");
    var transfer = test_transfer(1, 43000);
    var hashes: [10][20]u8 = undefined;
    var contacts: [transfers_max]Contact = undefined;
    const incoming: Incoming = .{
        .network = .{ .address = ip4(.{ 10, 0, 0, 1 }, 0), .prefix_bits = 24 },
        .source = ip4(.{ 10, 0, 0, 2 }, 9876),
        .announce = .{ .family = .ip4, .port = 62000, .info_hashes = &.{@splat(1)} },
    };
    for ([_]Privacy{ .private, .unknown }) |privacy| {
        transfer.privacy = privacy;
        try registry.update(transfer);
        try std.testing.expect(try registry.next(.{
            .interface_index = 0,
            .now_ms = 0,
        }, &hashes) == null);
        const discovered = try registry.contacts(incoming, &contacts);
        try std.testing.expectEqual(@as(usize, 0), discovered.len);
    }
    transfer.privacy = .public;
    transfer.active = false;
    try registry.update(transfer);
    try std.testing.expectEqual(@as(usize, 0), (try registry.contacts(incoming, &contacts)).len);
    transfer.active = true;
    try registry.update(transfer);
    const restrictions: [3]Access = .{
        .{ .enabled = false }, .{ .proxy_active = true }, .{ .bind_restricted = true },
    };
    for (restrictions) |access| {
        registry.access = access;
        try std.testing.expect(try registry.next(.{
            .interface_index = 0,
            .now_ms = 0,
        }, &hashes) == null);
        const discovered = try registry.contacts(incoming, &contacts);
        try std.testing.expectEqual(@as(usize, 0), discovered.len);
    }
}

test "LSD policy: self cookies and any own active listening port prevent self connections" {
    var registry = try Registry.init("self-cookie");
    try registry.update(test_transfer(1, 43000));
    try registry.update(test_transfer(2, 43001));
    var contacts: [transfers_max]Contact = undefined;
    var incoming: Incoming = .{
        .network = .{ .address = ip4(.{ 10, 0, 0, 1 }, 0), .prefix_bits = 24 },
        .source = ip4(.{ 10, 0, 0, 1 }, 9876),
        .announce = .{ .family = .ip4, .port = 43000, .info_hashes = &.{@splat(1)} },
    };
    try std.testing.expectEqual(@as(usize, 0), (try registry.contacts(incoming, &contacts)).len);
    incoming.announce.port = 50000;
    try std.testing.expectEqual(@as(usize, 2), (try registry.contacts(incoming, &contacts)).len);
    incoming.announce.cookie = "self-cookie";
    try std.testing.expectEqual(@as(usize, 0), (try registry.contacts(incoming, &contacts)).len);
    incoming.announce.cookie = null;
    incoming.announce.family = .ip6;
    try std.testing.expectEqual(@as(usize, 0), (try registry.contacts(incoming, &contacts)).len);
}

test "LSD policy: capacity and rejected updates preserve existing registrations" {
    var registry = try Registry.init("self-cookie");
    try registry.update(.{
        .handle = 1,
        .port = 0,
        .privacy = .unknown,
        .active = false,
        .hashes = &.{},
    });
    try std.testing.expectEqual(@as(u32, 1), registry.records[0].handle);
    for (1..transfers_max) |index|
        try registry.update(test_transfer(@intCast(index + 1), @intCast(43000 + index)));
    try std.testing.expectError(
        error.TooManyLsdTransfers,
        registry.update(test_transfer(transfers_max + 1, 44000)),
    );
    var invalid = test_transfer(1, 0);
    invalid.hashes = &.{};
    try std.testing.expectError(error.InvalidLsdAnnounce, registry.update(invalid));
    try std.testing.expect(registry.records[0].privacy == .unknown);
    invalid.port = 43000;
    invalid.hashes = &.{ @splat(1), @splat(2), @splat(3) };
    try std.testing.expectError(error.TooManyLsdHashes, registry.update(invalid));
    try std.testing.expect(registry.remove(1));
    try registry.update(test_transfer(transfers_max + 1, 44000));
    try std.testing.expectEqual(@as(u32, transfers_max + 1), registry.records[0].handle);
    try std.testing.expectError(error.InvalidHandle, registry.update(test_transfer(0, 44000)));
}

test "LSD policy: copied hashes and cookie outlive their caller buffers" {
    var cookie = "self-cookie".*;
    var registry = try Registry.init(&cookie);
    var hashes: [2][20]u8 = .{ @splat(1), @splat(2) };
    var transfer = test_transfer(1, 43000);
    transfer.hashes = &hashes;
    try registry.update(transfer);
    @memset(&cookie, 'x');
    @memset(std.mem.asBytes(&hashes), 0);
    try std.testing.expectEqualStrings("self-cookie", registry.cookie[0..registry.cookie_len]);
    var output: [10][20]u8 = undefined;
    const result = (try registry.next(.{ .interface_index = 0, .now_ms = 0 }, &output)).?;
    try std.testing.expect(std.mem.allEqual(u8, &result.hashes[0], 1));
    try std.testing.expect(std.mem.allEqual(u8, &result.hashes[1], 2));
    transfer.hashes = registry.records[0].hashes[0..2];
    transfer.port = 44000;
    try registry.update(transfer);
    try std.testing.expect(std.mem.allEqual(u8, &registry.records[0].hashes[1], 2));
}

test "LSD policy: clock upper bound and empty registry do not overflow" {
    var registry = try Registry.init("self-cookie");
    var output: [10][20]u8 = undefined;
    try std.testing.expect(try registry.next(.{
        .interface_index = 0,
        .now_ms = std.math.maxInt(u64),
    }, &output) == null);
    try registry.update(test_transfer(1, 43000));
    _ = (try registry.next(.{
        .interface_index = 0,
        .now_ms = std.math.maxInt(u64),
    }, &output)).?;
    try std.testing.expect(try registry.next(.{
        .interface_index = 0,
        .now_ms = std.math.maxInt(u64),
    }, &output) == null);
    try std.testing.expectError(error.LsdClockWentBack, registry.next(.{
        .interface_index = 0,
        .now_ms = std.math.maxInt(u64) - 1,
    }, &output));
    for ([_][]const u8{ "", "contains space", "bad\r\ncookie" }) |cookie|
        try std.testing.expectError(error.InvalidLsdCookie, Registry.init(cookie));
}

test "LSD policy: downloads without a TCP listener discover without announcing port zero" {
    var registry = try Registry.init("self-cookie");
    try registry.update(test_transfer(1, 0));
    var hashes: [10][20]u8 = undefined;
    try std.testing.expect(try registry.next(.{
        .interface_index = 0,
        .now_ms = 0,
    }, &hashes) == null);
    var output: [transfers_max]Contact = undefined;
    const contacts = try registry.contacts(.{
        .network = .{ .address = ip4(.{ 10, 0, 0, 1 }, 0), .prefix_bits = 24 },
        .source = ip4(.{ 10, 0, 0, 2 }, 9876),
        .announce = .{ .family = .ip4, .port = 62000, .info_hashes = &.{@splat(1)} },
    }, &output);
    try std.testing.expectEqual(@as(usize, 1), contacts.len);
    try registry.update(test_transfer(1, 43000));
    const announced = (try registry.next(.{ .interface_index = 0, .now_ms = 0 }, &hashes)).?;
    try std.testing.expectEqual(@as(u16, 43000), announced.port);
}

test "LSD policy: attached capacity announces every transfer in bounded packets" {
    const transfers = 600;
    const records = try std.testing.allocator.alloc(Record, transfers);
    defer std.testing.allocator.free(records);
    var registry = try Registry.init("scale-cookie");
    registry.attach(records);
    try std.testing.expectEqual(@as(usize, transfers), registry.capacity());
    var identities: [transfers][2][20]u8 = undefined;
    for (&identities, 0..) |*pair, index| {
        pair[0] = @splat(0);
        pair[1] = @splat(0xff);
        std.mem.writeInt(u32, pair[0][0..4], @intCast(index), .big);
        std.mem.writeInt(u32, pair[1][0..4], @intCast(index), .big);
        try registry.update(.{
            .handle = @intCast(index + 1),
            .port = 43000,
            .privacy = .public,
            .hashes = pair,
        });
    }
    var seen: [transfers]bool = @splat(false);
    var output: [wire.hashes_max][20]u8 = undefined;
    var now_ms: u64 = 0;
    for (0..transfers) |_| {
        const outbound = (try registry.next(.{
            .interface_index = 0,
            .now_ms = now_ms,
        }, &output)) orelse break;
        try std.testing.expect(outbound.hashes.len <= wire.hashes_max);
        try std.testing.expectEqual(@as(usize, wire.hashes_max), outbound.hashes.len);
        for (outbound.hashes) |hash| seen[std.mem.readInt(u32, hash[0..4], .big)] = true;
        now_ms += announce_spacing_ms;
        if (std.mem.allEqual(bool, &seen, true)) break;
    }
    try std.testing.expect(std.mem.allEqual(bool, &seen, true));
    const contacts = try std.testing.allocator.alloc(Contact, transfers);
    defer std.testing.allocator.free(contacts);
    const found = try registry.contacts(.{
        .network = .{ .address = ip4(.{ 10, 0, 0, 1 }, 0), .prefix_bits = 24 },
        .source = ip4(.{ 10, 0, 0, 2 }, 9876),
        .announce = .{ .family = .ip4, .port = 62000, .info_hashes = &.{identities[599][0]} },
    }, contacts);
    try std.testing.expectEqual(@as(usize, 1), found.len);
    try std.testing.expectEqual(@as(u32, transfers), found[0].handle);
}

test "LSD policy: local_service_announce_interval sets the per-record announce cadence" {
    var record: Record = .{};
    record.announced_ms[0] = 1000;
    try std.testing.expect(!try record.due(0, 60_999, 60_000));
    try std.testing.expect(try record.due(0, 61_000, 60_000));
    try std.testing.expect(!try record.due(0, 61_000, announce_interval_ms));
    const registry: Registry = .{};
    try std.testing.expectEqual(announce_interval_ms, registry.interval_ms);
}
