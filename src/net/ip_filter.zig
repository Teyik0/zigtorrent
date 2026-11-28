const std = @import("std");
const IpAddress = std.Io.net.IpAddress;

pub const ranges_max = 25000;
pub const Family = enum(u1) { ip4, ip6 };

pub fn peer_address(address: IpAddress) IpAddress {
    return switch (address) {
        .ip4 => address,
        .ip6 => |value| IpAddress.fromIp6(value),
    };
}

pub const Range = struct {
    first: u128,
    last: u128,
    family: Family = .ip6,

    pub fn addresses(first: IpAddress, last: IpAddress) !Range {
        if (address_family(first) != address_family(last)) return error.InvalidIpFilterRange;
        const result: Range = .{
            .first = address_key(first),
            .last = address_key(last),
            .family = address_family(first),
        };
        if (result.first > result.last) return error.InvalidIpFilterRange;
        return result;
    }

    pub fn subnet(address: IpAddress, prefix_bits: u8) !Range {
        const bits_max: u8 = if (address == .ip4) 32 else 128;
        if (prefix_bits > bits_max) return error.InvalidIpFilterPrefix;
        const prefix: u8 = if (address == .ip4) 96 + prefix_bits else prefix_bits;
        const full_mask: u128 = std.math.maxInt(u128);
        const suffix = if (prefix == 128) 0 else full_mask >> @as(u7, @intCast(prefix));
        const first = address_key(address) & ~suffix;
        return .{ .first = first, .last = first | suffix, .family = address_family(address) };
    }

    fn less_than(_: void, first: Range, second: Range) bool {
        if (first.family != second.family)
            return @backingInt(first.family) < @backingInt(second.family);
        return first.first < second.first or
            (first.first == second.first and first.last < second.last);
    }
};

pub const Table = struct {
    ranges: []const Range,

    pub fn contains(self: Table, address: IpAddress) bool {
        return self.contains_key(address_family(address), address_key(address));
    }

    fn contains_key(self: Table, family: Family, key: u128) bool {
        var start: usize = 0;
        var end = self.ranges.len;
        while (start < end) {
            const middle = start + (end - start) / 2;
            const range = self.ranges[middle];
            if (family != range.family) {
                if (@backingInt(family) < @backingInt(range.family)) {
                    end = middle;
                } else {
                    start = middle + 1;
                }
                continue;
            }
            if (key < range.first) {
                end = middle;
            } else if (key > range.last) {
                start = middle + 1;
            } else return true;
        }
        return false;
    }
};

pub fn compile(input: []const Range, storage: []Range) !Table {
    if (input.len > ranges_max) return error.TooManyIpFilterRanges;
    if (input.len > storage.len) return error.IpFilterStorageTooSmall;
    for (input) |range| {
        if (range.first > range.last) return error.InvalidIpFilterRange;
        if (range.family == .ip4 and range.last > std.math.maxInt(u32))
            return error.InvalidIpFilterRange;
    }
    const output = storage[0..input.len];
    if (input.len != 0 and input.ptr != output.ptr) {
        const input_start = @intFromPtr(input.ptr);
        const output_start = @intFromPtr(output.ptr);
        const distance = if (input_start < output_start)
            output_start - input_start
        else
            input_start - output_start;
        if (distance < input.len * @sizeOf(Range)) return error.AliasedIpFilterStorage;
        @memcpy(output, input);
    }
    std.sort.heap(Range, output, {}, Range.less_than);
    var length: usize = 0;
    for (output) |range| {
        if (length != 0 and range.family == output[length - 1].family and
            range.first <= output[length - 1].last +| 1)
        {
            output[length - 1].last = @max(output[length - 1].last, range.last);
            continue;
        }
        output[length] = range;
        length += 1;
    }
    return .{ .ranges = output[0..length] };
}

fn address_key(address: IpAddress) u128 {
    return switch (address) {
        .ip4 => |value| std.mem.readInt(u32, &value.bytes, .big),
        .ip6 => |value| std.mem.readInt(u128, &value.bytes, .big),
    };
}

fn address_family(address: IpAddress) Family {
    return if (address == .ip4) .ip4 else .ip6;
}

test "IP filter: peer canonicalization preserves raw rule namespaces and native IPv6" {
    const mapped = try IpAddress.parse("::ffff:192.0.2.7", 6881);
    const ipv4 = try IpAddress.parse("192.0.2.7", 6881);
    try std.testing.expectEqualDeep(ipv4, peer_address(mapped));
    try std.testing.expectEqualDeep(ipv4, peer_address(ipv4));
    var ipv6: IpAddress = .{ .ip6 = .loopback(1234) };
    ipv6.ip6.interface.index = 2;
    try std.testing.expectEqualDeep(ipv6, peer_address(ipv6));
    var storage: [1]Range = undefined;
    const table = try compile(&.{try Range.subnet(.{ .ip6 = .loopback(0) }, 0)}, &storage);
    try std.testing.expect(table.contains(mapped));
    try std.testing.expect(!table.contains(peer_address(mapped)));
}

test "IP filter: independent address families preserve libtorrent subnet semantics" {
    var storage: [3]Range = undefined;
    const source = [_]Range{
        try Range.subnet(try IpAddress.parse("192.0.2.199", 0), 24),
        try Range.subnet(try IpAddress.parse("2001:db8:1234::7", 0), 48),
        try Range.subnet(try IpAddress.parse("::1", 0), 128),
    };
    const table = try compile(&source, &storage);
    for ([_][]const u8{
        "192.0.2.0", "192.0.2.255", "2001:db8:1234:ffff::1", "::1",
    }) |text| try std.testing.expect(table.contains(try IpAddress.parse(text, 6881)));
    for ([_][]const u8{
        "192.0.1.255", "192.0.3.0", "::ffff:192.0.2.7", "2001:db8:1235::", "::2",
    }) |text| try std.testing.expect(!table.contains(try IpAddress.parse(text, 1)));
    const all_v4 = [_]Range{try Range.subnet(try IpAddress.parse("1.2.3.4", 0), 0)};
    const ipv4 = try compile(&all_v4, &storage);
    try std.testing.expect(ipv4.contains(try IpAddress.parse("255.255.255.255", 0)));
    try std.testing.expect(!ipv4.contains(try IpAddress.parse("::ffff:0.0.0.0", 0)));
    try std.testing.expect(!ipv4.contains(try IpAddress.parse("2001:db8::1", 0)));
    const all_v6 = [_]Range{try Range.subnet(try IpAddress.parse("::", 0), 0)};
    const ipv6 = try compile(&all_v6, &storage);
    try std.testing.expect(!ipv6.contains(try IpAddress.parse("1.2.3.4", 0)));
    try std.testing.expect(ipv6.contains(try IpAddress.parse("ffff:ffff:ffff:ffff::1", 0)));
    const mapped = [_]Range{try Range.subnet(try IpAddress.parse("::ffff:192.0.2.0", 0), 120)};
    const mapped_v6 = try compile(&mapped, &storage);
    try std.testing.expect(mapped_v6.contains(try IpAddress.parse("::ffff:192.0.2.1", 0)));
    try std.testing.expect(!mapped_v6.contains(try IpAddress.parse("192.0.2.1", 0)));
}

test "IP filter: unordered nested adjacent duplicate and maximum ranges merge in place" {
    var ranges = [_]Range{
        .{ .first = 9, .last = 12 },
        .{ .first = 2, .last = 3 },
        .{ .first = 1, .last = 7 },
        .{ .first = 9, .last = 12 },
        .{ .first = std.math.maxInt(u128), .last = std.math.maxInt(u128) },
        .{ .first = 8, .last = 8 },
    };
    const table = try compile(&ranges, &ranges);
    try std.testing.expectEqual(@as(usize, 2), table.ranges.len);
    try std.testing.expectEqualDeep(Range{ .first = 1, .last = 12 }, table.ranges[0]);
    try std.testing.expect(table.contains_key(.ip6, 1));
    try std.testing.expect(table.contains_key(.ip6, 12));
    try std.testing.expect(!table.contains_key(.ip6, 0));
    try std.testing.expect(!table.contains_key(.ip6, 13));
    try std.testing.expect(table.contains_key(.ip6, std.math.maxInt(u128)));
    const empty = try compile(&.{}, &.{});
    try std.testing.expect(!empty.contains_key(.ip6, 0));
}

test "IP filter: invalid bounds capacity and alias errors preserve caller storage" {
    const sentinel: Range = .{ .first = 4, .last = 7 };
    var storage = [_]Range{ sentinel, sentinel, sentinel };
    const bad = [_]Range{ sentinel, .{ .first = 9, .last = 1 } };
    try std.testing.expectError(error.InvalidIpFilterRange, compile(&bad, &storage));
    try std.testing.expectEqualDeep([_]Range{ sentinel, sentinel, sentinel }, storage);
    try std.testing.expectError(error.IpFilterStorageTooSmall, compile(&storage, storage[0..2]));
    try std.testing.expectError(error.AliasedIpFilterStorage, compile(storage[0..2], storage[1..]));
    try std.testing.expectEqualDeep([_]Range{ sentinel, sentinel, sentinel }, storage);
    try std.testing.expectError(
        error.InvalidIpFilterPrefix,
        Range.subnet(.{ .ip4 = .loopback(0) }, 33),
    );
    try std.testing.expectError(
        error.InvalidIpFilterPrefix,
        Range.subnet(.{ .ip6 = .loopback(0) }, 129),
    );
    try std.testing.expectError(error.InvalidIpFilterRange, Range.addresses(
        try IpAddress.parse("192.0.2.2", 0),
        try IpAddress.parse("192.0.2.1", 0),
    ));
    try std.testing.expectError(error.InvalidIpFilterRange, Range.addresses(
        try IpAddress.parse("192.0.2.1", 0),
        try IpAddress.parse("::1", 0),
    ));
    try std.testing.expectError(error.InvalidIpFilterRange, compile(&.{
        .{ .first = 0, .last = @as(u128, 1) << 32, .family = .ip4 },
    }, &storage));
}

test "IP filter: overlapping numeric values remain separate across address families" {
    var storage: [2]Range = undefined;
    const source = [_]Range{
        .{ .first = 1, .last = 2, .family = .ip6 },
        .{ .first = 1, .last = 1, .family = .ip4 },
    };
    const table = try compile(&source, &storage);
    try std.testing.expectEqual(@as(usize, 2), table.ranges.len);
    try std.testing.expect(table.contains(try IpAddress.parse("0.0.0.1", 0)));
    try std.testing.expect(!table.contains(try IpAddress.parse("0.0.0.2", 0)));
    try std.testing.expect(table.contains(try IpAddress.parse("::2", 0)));
}

test "IP filter: bounded capacity and binary queries agree with linear range membership" {
    const input = try std.testing.allocator.alloc(Range, ranges_max + 1);
    defer std.testing.allocator.free(input);
    const storage = try std.testing.allocator.alloc(Range, ranges_max);
    defer std.testing.allocator.free(storage);
    for (input, 0..) |*range, index| {
        const key = (ranges_max - index) * 2;
        range.* = .{ .first = key, .last = key };
    }
    try std.testing.expectError(error.TooManyIpFilterRanges, compile(input, storage));
    const table = try compile(input[0..ranges_max], storage);
    try std.testing.expectEqual(@as(usize, ranges_max), table.ranges.len);
    for (0..ranges_max * 2 + 2) |key|
        try std.testing.expectEqual(
            key != 0 and key <= ranges_max * 2 and key % 2 == 0,
            table.contains_key(.ip6, key),
        );
    var random: std.Random.DefaultPrng = .init(123);
    var ranges: [256]Range = undefined;
    var merged: [256]Range = undefined;
    for (&ranges) |*range| {
        const first = random.random().int(u16);
        range.* = .{ .first = first, .last = first + @as(u128, random.random().int(u8)) };
    }
    const union_table = try compile(&ranges, &merged);
    for (0..4096) |_| {
        const key = random.random().int(u16);
        var expected = false;
        for (ranges) |range| expected = expected or (key >= range.first and key <= range.last);
        try std.testing.expectEqual(expected, union_table.contains_key(.ip6, key));
    }
}
