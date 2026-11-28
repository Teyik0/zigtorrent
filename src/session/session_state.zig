const std = @import("std");
const Io = std.Io;
const bencode = @import("../bencode.zig");
const ip_filter = @import("../net/ip_filter.zig");
const ip_filter_rules = @import("../net/ip_filter_rules.zig");
const peer_classes = @import("peer_classes.zig");

pub const range_bytes = 33;
pub const port_run_bytes = 4;
pub const class_bytes = 14;
pub const ranges_max = ip_filter.ranges_max;
pub const port_runs_max = ip_filter_rules.port_rules_max;
const ip_key = "ip filter";
const classes_key = "peer classes";
const ports_key = "port filter";
const length_digits_max = 7;
pub const bytes_max = entry_bytes(ip_key, ranges_max * range_bytes) +
    entry_bytes(classes_key, peer_classes.classes_count * class_bytes) +
    entry_bytes(ports_key, port_runs_max * port_run_bytes);

fn entry_bytes(comptime name: []const u8, comptime payload_bytes: usize) usize {
    return 2 * (length_digits_max + 1) + name.len + payload_bytes;
}

pub const Classes = [peer_classes.classes_count]peer_classes.Info;

pub const Extras = struct {
    ip_ranges: []const ip_filter.Range = &.{},
    port_filter: ?*const ip_filter_rules.PortFilter = null,
    classes: ?Classes = null,
};

pub const Decoded = struct {
    ip_ranges: ?[]const ip_filter.Range = null,
    port_rules: ?[]const ip_filter_rules.PortRule = null,
    classes: ?Classes = null,
};

pub const Buffers = struct {
    ranges: []ip_filter.Range,
    port_rules: []ip_filter_rules.PortRule,
};

pub fn encode(writer: *Io.Writer, extras: Extras) !void {
    if (extras.ip_ranges.len > ranges_max) return error.TooManyIpFilterRanges;
    try writer.print("{d}:{s}{d}:", .{ ip_key.len, ip_key, extras.ip_ranges.len * range_bytes });
    for (extras.ip_ranges) |range| try encode_range(writer, range);
    if (extras.classes) |classes| {
        const length = classes.len * class_bytes;
        try writer.print("{d}:{s}{d}:", .{ classes_key.len, classes_key, length });
        for (classes) |info| try encode_class(writer, info);
    }
    const filter = extras.port_filter orelse return;
    var runs: [port_runs_max]ip_filter_rules.PortRule = undefined;
    const listed = try port_runs(filter, &runs);
    try writer.print("{d}:{s}{d}:", .{ ports_key.len, ports_key, listed.len * port_run_bytes });
    for (listed) |run| {
        var bytes: [port_run_bytes]u8 = undefined;
        std.mem.writeInt(u16, bytes[0..2], run.first, .big);
        std.mem.writeInt(u16, bytes[2..4], run.last, .big);
        try writer.writeAll(&bytes);
    }
}

fn encode_range(writer: *Io.Writer, range: ip_filter.Range) !void {
    var bytes: [range_bytes]u8 = undefined;
    bytes[0] = @backingInt(range.family);
    std.mem.writeInt(u128, bytes[1..17], range.first, .big);
    std.mem.writeInt(u128, bytes[17..33], range.last, .big);
    try writer.writeAll(&bytes);
}

fn encode_class(writer: *Io.Writer, info: peer_classes.Info) !void {
    var bytes: [class_bytes]u8 = @splat(0);
    std.mem.writeInt(i32, bytes[0..4], info.upload_limit_bytes_s, .little);
    std.mem.writeInt(i32, bytes[4..8], info.download_limit_bytes_s, .little);
    std.mem.writeInt(u16, bytes[8..10], info.connection_limit_factor, .little);
    bytes[10] = @intFromBool(info.ignore_unchoke_slots);
    bytes[11] = info.upload_priority;
    bytes[12] = info.download_priority;
    try writer.writeAll(&bytes);
}

pub fn port_runs(
    filter: *const ip_filter_rules.PortFilter,
    output: []ip_filter_rules.PortRule,
) ![]const ip_filter_rules.PortRule {
    var count: usize = 0;
    var port: u32 = 0;
    while (port < ip_filter_rules.ports_count) {
        if (filter.allows(@intCast(port))) {
            port += 1;
            continue;
        }
        const first = port;
        while (port < ip_filter_rules.ports_count and !filter.allows(@intCast(port))) port += 1;
        if (count == output.len) return error.TooManyPortFilterRules;
        output[count] = .{
            .first = @intCast(first),
            .last = @intCast(port - 1),
            .flags = ip_filter_rules.flag_blocked,
        };
        count += 1;
    }
    return output[0..count];
}

pub fn decode(tree: bencode.Tree, root: bencode.NodeIndex, buffers: Buffers) !Decoded {
    var result: Decoded = .{};
    if (try payload(tree, root, ip_key, range_bytes)) |bytes| {
        const count = bytes.len / range_bytes;
        if (count > ranges_max or count > buffers.ranges.len) return error.TooManyIpFilterRanges;
        for (buffers.ranges[0..count], 0..) |*range, index| {
            range.* = try decode_range(bytes[index * range_bytes ..][0..range_bytes]);
        }
        result.ip_ranges = buffers.ranges[0..count];
    }
    if (try payload(tree, root, classes_key, class_bytes)) |bytes| {
        if (bytes.len != peer_classes.classes_count * class_bytes)
            return error.InvalidSessionState;
        var classes: Classes = undefined;
        for (&classes, 0..) |*info, index| {
            info.* = try decode_class(bytes[index * class_bytes ..][0..class_bytes]);
        }
        result.classes = classes;
    }
    if (try payload(tree, root, ports_key, port_run_bytes)) |bytes| {
        const count = bytes.len / port_run_bytes;
        if (count > port_runs_max or count > buffers.port_rules.len)
            return error.TooManyPortFilterRules;
        for (buffers.port_rules[0..count], 0..) |*rule, index| {
            const raw = bytes[index * port_run_bytes ..][0..port_run_bytes];
            rule.* = .{
                .first = std.mem.readInt(u16, raw[0..2], .big),
                .last = std.mem.readInt(u16, raw[2..4], .big),
                .flags = ip_filter_rules.flag_blocked,
            };
            if (rule.first > rule.last) return error.InvalidSessionState;
        }
        result.port_rules = buffers.port_rules[0..count];
    }
    return result;
}

fn payload(
    tree: bencode.Tree,
    root: bencode.NodeIndex,
    name: []const u8,
    record_bytes: usize,
) !?[]const u8 {
    const index = tree.get(root, name) orelse return null;
    const node = tree.get_node(index) orelse return error.InvalidSessionState;
    if (node.data != .string) return error.InvalidSessionState;
    const bytes = tree.bytes(node.data.string) orelse return error.InvalidSessionState;
    if (bytes.len % record_bytes != 0) return error.InvalidSessionState;
    return bytes;
}

fn decode_range(bytes: *const [range_bytes]u8) !ip_filter.Range {
    if (bytes[0] > 1) return error.InvalidSessionState;
    const range: ip_filter.Range = .{
        .family = @fromBackingInt(@as(u1, @intCast(bytes[0]))),
        .first = std.mem.readInt(u128, bytes[1..17], .big),
        .last = std.mem.readInt(u128, bytes[17..33], .big),
    };
    if (range.first > range.last) return error.InvalidSessionState;
    if (range.family == .ip4 and range.last > std.math.maxInt(u32))
        return error.InvalidSessionState;
    return range;
}

fn decode_class(bytes: *const [class_bytes]u8) !peer_classes.Info {
    if (bytes[10] > 1 or bytes[13] != 0) return error.InvalidSessionState;
    const info: peer_classes.Info = .{
        .upload_limit_bytes_s = std.mem.readInt(i32, bytes[0..4], .little),
        .download_limit_bytes_s = std.mem.readInt(i32, bytes[4..8], .little),
        .connection_limit_factor = std.mem.readInt(u16, bytes[8..10], .little),
        .ignore_unchoke_slots = bytes[10] == 1,
        .upload_priority = bytes[11],
        .download_priority = bytes[12],
    };
    info.validate() catch return error.InvalidSessionState;
    return info;
}

fn parse_document(source: []const u8, nodes: []bencode.Node) !bencode.Tree {
    return bencode.parse_with_buffer(source, nodes, .{});
}

test "session state: ip filter, port filter and peer classes round trip" {
    var output: [1024]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    try writer.writeByte('d');
    const ranges = [_]ip_filter.Range{
        .{ .first = 10, .last = 20, .family = .ip4 },
        .{ .first = 1, .last = std.math.maxInt(u128), .family = .ip6 },
    };
    const filter = try ip_filter_rules.PortFilter.compile(&.{
        .{ .first = 100, .last = 200, .flags = ip_filter_rules.flag_blocked },
        .{ .first = 150, .last = 150, .flags = 0 },
    });
    var classes = peer_classes.defaults();
    classes[1].upload_limit_bytes_s = 4096;
    classes[2].connection_limit_factor = 50;
    try encode(&writer, .{ .ip_ranges = &ranges, .port_filter = &filter, .classes = classes });
    try writer.writeByte('e');
    var nodes: [16]bencode.Node = undefined;
    const tree = try parse_document(writer.buffered(), &nodes);
    var decoded_ranges: [4]ip_filter.Range = undefined;
    var decoded_rules: [4]ip_filter_rules.PortRule = undefined;
    const decoded = try decode(tree, tree.root_index, .{
        .ranges = &decoded_ranges,
        .port_rules = &decoded_rules,
    });
    try std.testing.expectEqualSlices(ip_filter.Range, &ranges, decoded.ip_ranges.?);
    const rules = decoded.port_rules.?;
    try std.testing.expectEqual(@as(usize, 2), rules.len);
    try std.testing.expectEqual(@as(u16, 149), rules[0].last);
    try std.testing.expectEqual(@as(u16, 151), rules[1].first);
    try std.testing.expectEqualDeep(classes, decoded.classes.?);
}

test "session state: malformed and oversized sections are rejected" {
    var nodes: [8]bencode.Node = undefined;
    var ranges: [1]ip_filter.Range = undefined;
    var rules: [1]ip_filter_rules.PortRule = undefined;
    const buffers: Buffers = .{ .ranges = &ranges, .port_rules = &rules };
    const cases = [_][]const u8{
        "d9:ip filter3:abce",
        "d9:ip filteri1ee",
        "d12:peer classes14:" ++ @as([14]u8, @splat(0)) ++ "e",
        "d11:port filter4:\x00\x02\x00\x01e",
    };
    for (cases) |source| {
        const tree = try parse_document(source, &nodes);
        try std.testing.expectError(error.InvalidSessionState, decode(
            tree,
            tree.root_index,
            buffers,
        ));
    }
    const two = "d9:ip filter66:" ++ @as([66]u8, @splat(0)) ++ "e";
    const tree = try parse_document(two, &nodes);
    try std.testing.expectError(error.TooManyIpFilterRanges, decode(
        tree,
        tree.root_index,
        buffers,
    ));
    const empty = try parse_document("de", &nodes);
    const decoded = try decode(empty, empty.root_index, buffers);
    try std.testing.expect(decoded.ip_ranges == null and decoded.classes == null);
}
