const std = @import("std");
const IpAddress = std.Io.net.IpAddress;
const filter = @import("ip_filter.zig");

pub const rules_max = filter.ranges_max;
pub const points_max = rules_max * 2;
pub const port_rules_max = 256;
pub const flag_blocked: u32 = 1;
pub const ports_count = 65536;

pub const Rule = struct {
    first: IpAddress,
    last: IpAddress,
    flags: u32,
};

pub const PortRule = struct {
    first: u16,
    last: u16,
    flags: u32,
};

const Key = u130;

const Span = struct { start: Key, end: Key, blocked: bool };

pub const Workspace = struct {
    points: [points_max]Key = undefined,
    parent: [points_max]u32 = undefined,
    blocked: [points_max]bool = undefined,
    ranges: [filter.ranges_max]filter.Range = undefined,
};

pub fn compile(rules: []const Rule, workspace: *Workspace) ![]const filter.Range {
    if (rules.len > rules_max) return error.TooManyIpFilterRanges;
    var points_len: usize = 0;
    for (rules) |rule| {
        const span = try span_of(rule);
        workspace.points[points_len] = span.start;
        workspace.points[points_len + 1] = span.end;
        points_len += 2;
    }
    const points = unique_sorted(workspace.points[0..points_len]);
    for (0..points.len) |index| {
        workspace.parent[index] = @intCast(index);
        workspace.blocked[index] = false;
    }
    var remaining = rules.len;
    while (remaining > 0) {
        remaining -= 1;
        const span = try span_of(rules[remaining]);
        paint(workspace, points, span);
    }
    return emit(workspace, points);
}

fn span_of(rule: Rule) !Span {
    if (rule.flags & ~flag_blocked != 0) return error.InvalidIpFilterFlags;
    const range = try filter.Range.addresses(rule.first, rule.last);
    const family: Key = @backingInt(range.family);
    const base = family << 129;
    return .{
        .start = base | range.first,
        .end = base | (@as(Key, range.last) + 1),
        .blocked = rule.flags & flag_blocked != 0,
    };
}

fn unique_sorted(points: []Key) []Key {
    std.sort.heap(Key, points, {}, std.sort.asc(Key));
    var length: usize = 0;
    for (points) |point| {
        if (length != 0 and points[length - 1] == point) continue;
        points[length] = point;
        length += 1;
    }
    return points[0..length];
}

fn locate(points: []const Key, key: Key) u32 {
    var low: usize = 0;
    var high: usize = points.len;
    while (low < high) {
        const middle = low + (high - low) / 2;
        if (points[middle] < key) low = middle + 1 else high = middle;
    }
    std.debug.assert(low < points.len and points[low] == key);
    return @intCast(low);
}

fn find(parent: []u32, start: u32) u32 {
    var root = start;
    while (parent[root] != root) root = parent[root];
    var cursor = start;
    while (parent[cursor] != root) {
        const next = parent[cursor];
        parent[cursor] = root;
        cursor = next;
    }
    return root;
}

fn paint(workspace: *Workspace, points: []const Key, span: Span) void {
    const parent = workspace.parent[0..points.len];
    const end = locate(points, span.end);
    var segment = find(parent, locate(points, span.start));
    while (segment < end) {
        workspace.blocked[segment] = span.blocked;
        parent[segment] = segment + 1;
        segment = find(parent, segment + 1);
    }
}

fn emit(workspace: *Workspace, points: []const Key) ![]const filter.Range {
    var length: usize = 0;
    if (points.len < 2) return workspace.ranges[0..0];
    for (0..points.len - 1) |index| {
        if (!workspace.blocked[index] or workspace.parent[index] == index) continue;
        const family: filter.Family = if (points[index] >> 129 == 0) .ip4 else .ip6;
        const mask: Key = (@as(Key, 1) << 129) - 1;
        const first: u128 = @intCast(points[index] & mask);
        const last: u128 = @intCast((points[index + 1] & mask) - 1);
        if (length != 0 and workspace.ranges[length - 1].family == family and
            workspace.ranges[length - 1].last +| 1 == first)
        {
            workspace.ranges[length - 1].last = last;
            continue;
        }
        if (length == filter.ranges_max) return error.TooManyIpFilterRanges;
        workspace.ranges[length] = .{ .first = first, .last = last, .family = family };
        length += 1;
    }
    return workspace.ranges[0..length];
}

pub const PortFilter = struct {
    blocked: [ports_count / 8]u8 = @splat(0),
    rules_count: u32 = 0,

    pub fn compile(rules: []const PortRule) !PortFilter {
        if (rules.len > port_rules_max) return error.TooManyPortFilterRules;
        var result: PortFilter = .{ .rules_count = @intCast(rules.len) };
        for (rules) |rule| {
            if (rule.flags & ~flag_blocked != 0) return error.InvalidPortFilterFlags;
            if (rule.first > rule.last) return error.InvalidPortFilterRange;
            result.apply(rule.first, rule.last, rule.flags & flag_blocked != 0);
        }
        return result;
    }

    fn apply(self: *PortFilter, first: u16, last: u16, blocked: bool) void {
        var port: u32 = first;
        while (port <= last) : (port += 1) {
            const mask = @as(u8, 1) << @as(u3, @intCast(port % 8));
            if (blocked) self.blocked[port / 8] |= mask else self.blocked[port / 8] &= ~mask;
        }
    }

    pub fn allows(self: *const PortFilter, port: u16) bool {
        const mask = @as(u8, 1) << @as(u3, @intCast(port % 8));
        return self.blocked[port / 8] & mask == 0;
    }
};

fn ip4(bytes: [4]u8) IpAddress {
    return .{ .ip4 = .{ .bytes = bytes, .port = 0 } };
}

fn table_of(ranges: []const filter.Range) filter.Table {
    return .{ .ranges = ranges };
}

test "IP filter rules: later allow rules carve holes and later blocks override allows" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const rules = [_]Rule{
        .{ .first = ip4(.{ 10, 0, 0, 0 }), .last = ip4(.{ 10, 255, 255, 255 }), .flags = 1 },
        .{ .first = ip4(.{ 10, 1, 0, 0 }), .last = ip4(.{ 10, 1, 255, 255 }), .flags = 0 },
        .{ .first = ip4(.{ 10, 1, 2, 0 }), .last = ip4(.{ 10, 1, 2, 255 }), .flags = 1 },
    };
    const ranges = try compile(&rules, workspace);
    try std.testing.expectEqual(@as(usize, 3), ranges.len);
    const table = table_of(ranges);
    try std.testing.expect(table.contains(ip4(.{ 10, 0, 0, 1 })));
    try std.testing.expect(!table.contains(ip4(.{ 10, 1, 0, 1 })));
    try std.testing.expect(table.contains(ip4(.{ 10, 1, 2, 9 })));
    try std.testing.expect(!table.contains(ip4(.{ 10, 1, 3, 9 })));
    try std.testing.expect(table.contains(ip4(.{ 10, 2, 0, 0 })));
    try std.testing.expect(!table.contains(ip4(.{ 11, 0, 0, 0 })));
}

test "IP filter rules: families stay separate and full IPv6 range does not overflow" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const all6_first: IpAddress = .{ .ip6 = .{ .bytes = @splat(0), .port = 0 } };
    const all6_last: IpAddress = .{ .ip6 = .{ .bytes = @splat(0xff), .port = 0 } };
    const rules = [_]Rule{
        .{ .first = all6_first, .last = all6_last, .flags = 1 },
        .{ .first = ip4(.{ 1, 2, 3, 4 }), .last = ip4(.{ 1, 2, 3, 4 }), .flags = 1 },
        .{ .first = ip4(.{ 0, 0, 0, 0 }), .last = ip4(.{ 255, 255, 255, 255 }), .flags = 0 },
    };
    const ranges = try compile(&rules, workspace);
    const table = table_of(ranges);
    try std.testing.expect(!table.contains(ip4(.{ 1, 2, 3, 4 })));
    try std.testing.expect(table.contains(all6_last));
    try std.testing.expect(table.contains(all6_first));
    try std.testing.expectEqual(@as(usize, 1), ranges.len);
}

test "IP filter rules: invalid flags mixed families and empty input are explicit" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    try std.testing.expectEqual(@as(usize, 0), (try compile(&.{}, workspace)).len);
    const one = ip4(.{ 1, 0, 0, 0 });
    const flags = [_]Rule{.{ .first = one, .last = one, .flags = 2 }};
    try std.testing.expectError(error.InvalidIpFilterFlags, compile(&flags, workspace));
    const mixed = [_]Rule{.{
        .first = ip4(.{ 1, 0, 0, 0 }),
        .last = .{ .ip6 = .{ .bytes = @splat(1), .port = 0 } },
        .flags = 1,
    }};
    try std.testing.expectError(error.InvalidIpFilterRange, compile(&mixed, workspace));
    const inverted = [_]Rule{.{ .first = ip4(.{ 2, 0, 0, 0 }), .last = one, .flags = 1 }};
    try std.testing.expectError(error.InvalidIpFilterRange, compile(&inverted, workspace));
}

test "IP filter rules: painting agrees with a linear last-rule-wins reference" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var prng = std.Random.DefaultPrng.init(0x5eed);
    const random = prng.random();
    var rules: [64]Rule = undefined;
    for (&rules) |*rule| {
        const first = random.uintLessThan(u8, 200);
        const length = random.uintLessThan(u8, 50);
        rule.* = .{
            .first = ip4(.{ 9, 0, 0, first }),
            .last = ip4(.{ 9, 0, 0, first + length }),
            .flags = random.uintLessThan(u32, 2),
        };
    }
    const table = table_of(try compile(&rules, workspace));
    for (0..256) |value| {
        var expected = false;
        for (rules) |rule| {
            if (value >= rule.first.ip4.bytes[3] and value <= rule.last.ip4.bytes[3])
                expected = rule.flags == 1;
        }
        try std.testing.expectEqual(expected, table.contains(ip4(.{ 9, 0, 0, @intCast(value) })));
    }
}

test "IP filter rules: port filter applies rules in order with explicit bounds" {
    const filter_value = try PortFilter.compile(&.{
        .{ .first = 0, .last = 1023, .flags = 1 },
        .{ .first = 80, .last = 80, .flags = 0 },
        .{ .first = 65535, .last = 65535, .flags = 1 },
    });
    try std.testing.expect(!filter_value.allows(22));
    try std.testing.expect(filter_value.allows(80));
    try std.testing.expect(filter_value.allows(6881));
    try std.testing.expect(!filter_value.allows(65535));
    try std.testing.expectError(
        error.InvalidPortFilterRange,
        PortFilter.compile(&.{.{ .first = 9, .last = 8, .flags = 1 }}),
    );
    try std.testing.expectError(
        error.InvalidPortFilterFlags,
        PortFilter.compile(&.{.{ .first = 1, .last = 1, .flags = 4 }}),
    );
}
