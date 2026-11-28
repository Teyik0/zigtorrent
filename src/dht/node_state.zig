const std = @import("std");
const Io = std.Io;
const bencode = @import("../bencode.zig");
const message = @import("message.zig");
const cache_codec = @import("routing_cache.zig");
const torrents = @import("torrents.zig");

pub const ip4_stride = 26;
pub const ip6_stride = 38;
pub const envelope_bytes_max = 96;
pub const state_bytes_max = envelope_bytes_max +
    cache_codec.nodes_max * (ip4_stride + ip6_stride);
const parser_nodes_max = 32;

pub const FamilyState = struct { node_id: [20]u8, nodes: []const u8 };
pub const Restored = struct {
    ip4: ?FamilyState = null,
    ip6: ?FamilyState = null,

    pub fn table(self: Restored, family: torrents.Family, scratch: []u8) ![]const u8 {
        const ipv6 = family == .ip6;
        const saved = (if (ipv6) self.ip6 else self.ip4) orelse return scratch[0..0];
        var encoder = try cache_codec.Encoder.init(scratch, .{
            .node_id = saved.node_id,
            .ipv6 = ipv6,
        });
        const stride: usize = if (ipv6) ip6_stride else ip4_stride;
        var offset: usize = 0;
        while (offset < saved.nodes.len) : (offset += stride) {
            const record = saved.nodes[offset..][0..stride];
            const address = message.compact(record[20..]) catch continue;
            encoder.append(.{ .id = record[0..20].*, .address = address }) catch |err| {
                if (err == error.DhtCacheCapacity) break;
                continue;
            };
        }
        return encoder.finish();
    }
};

pub fn decode(source: []const u8) !Restored {
    if (source.len == 0) return .{};
    if (source.len > state_bytes_max) return error.DhtStateTooLarge;
    var nodes: [parser_nodes_max]bencode.Node = undefined;
    const tree = bencode.parse_with_buffer(source, &nodes, .{}) catch
        return error.InvalidDhtState;
    const root = tree.root() orelse return error.InvalidDhtState;
    if (root.data != .dict) return error.InvalidDhtState;
    return .{
        .ip4 = try family_state(tree, "node-id", "nodes", ip4_stride),
        .ip6 = try family_state(tree, "node-id6", "nodes6", ip6_stride),
    };
}

fn family_state(
    tree: bencode.Tree,
    id_key: []const u8,
    nodes_key: []const u8,
    stride: usize,
) !?FamilyState {
    const id = try optional_string(tree, id_key);
    const nodes = try optional_string(tree, nodes_key) orelse "";
    const node_id = id orelse {
        if (nodes.len != 0) return error.InvalidDhtState;
        return null;
    };
    if (node_id.len != 20) return error.InvalidDhtState;
    if (nodes.len % stride != 0) return error.InvalidDhtState;
    if (nodes.len / stride > cache_codec.nodes_max) return error.InvalidDhtState;
    return .{ .node_id = node_id[0..20].*, .nodes = nodes };
}

fn optional_string(tree: bencode.Tree, key: []const u8) !?[]const u8 {
    const index = tree.get(tree.root_index, key) orelse return null;
    const node = tree.get_node(index) orelse return error.InvalidDhtState;
    if (node.data != .string) return error.InvalidDhtState;
    return tree.bytes(node.data.string) orelse error.InvalidDhtState;
}

pub const Encoder = struct {
    output: []u8,
    ip4: ?cache_codec.Decoded = null,
    ip6: ?cache_codec.Decoded = null,

    pub fn init(output: []u8) !Encoder {
        if (output.len < envelope_bytes_max) return error.BufferTooSmall;
        return .{ .output = output };
    }

    pub fn append(self: *Encoder, table: cache_codec.Decoded) !void {
        const slot = if (table.ipv6) &self.ip6 else &self.ip4;
        if (slot.* != null) return error.DhtStateDuplicateFamily;
        slot.* = table;
    }

    pub fn finish(self: *Encoder) ![]const u8 {
        var writer: Io.Writer = .fixed(self.output);
        writer.writeByte('d') catch return error.BufferTooSmall;
        if (self.ip4) |table| try write_id(&writer, "7:node-id", table);
        if (self.ip6) |table| try write_id(&writer, "8:node-id6", table);
        if (self.ip4) |table| try write_nodes(&writer, "5:nodes", table);
        if (self.ip6) |table| try write_nodes(&writer, "6:nodes6", table);
        writer.writeByte('e') catch return error.BufferTooSmall;
        return writer.buffered();
    }
};

fn write_id(writer: *Io.Writer, key: []const u8, table: cache_codec.Decoded) !void {
    writer.writeAll(key) catch return error.BufferTooSmall;
    writer.writeAll("20:") catch return error.BufferTooSmall;
    writer.writeAll(&table.node_id) catch return error.BufferTooSmall;
}

fn write_nodes(writer: *Io.Writer, key: []const u8, table: cache_codec.Decoded) !void {
    const records = table.source[cache_codec.header_bytes..];
    writer.writeAll(key) catch return error.BufferTooSmall;
    writer.print("{d}:", .{records.len}) catch return error.BufferTooSmall;
    writer.writeAll(records) catch return error.BufferTooSmall;
}

fn test_table(output: []u8, ipv6: bool, count: u16) !cache_codec.Decoded {
    var encoder = try cache_codec.Encoder.init(output, .{ .node_id = @splat(0xaa), .ipv6 = ipv6 });
    for (0..count) |index| {
        var id: [20]u8 = @splat(0x11);
        std.mem.writeInt(u16, id[18..20], @intCast(index), .big);
        const port: u16 = @intCast(2000 + index);
        try encoder.append(.{
            .id = id,
            .address = if (ipv6) .{ .ip6 = .loopback(port) } else .{ .ip4 = .loopback(port) },
        });
    }
    return cache_codec.decode(try encoder.finish());
}

test "DHT node state: save_state round trip keeps node ids and both families" {
    var ip4_bytes: [cache_codec.bytes_max]u8 = undefined;
    var ip6_bytes: [cache_codec.bytes_max]u8 = undefined;
    var output: [4096]u8 = undefined;
    var encoder = try Encoder.init(&output);
    try encoder.append(try test_table(&ip4_bytes, false, 5));
    try encoder.append(try test_table(&ip6_bytes, true, 3));
    try std.testing.expectError(
        error.DhtStateDuplicateFamily,
        encoder.append(try test_table(&ip4_bytes, false, 1)),
    );
    const saved = try encoder.finish();
    try std.testing.expect(std.mem.startsWith(u8, saved, "d7:node-id20:"));
    const restored = try decode(saved);
    try std.testing.expectEqualSlices(u8, &@as([20]u8, @splat(0xaa)), &restored.ip4.?.node_id);
    try std.testing.expectEqual(@as(usize, 5 * ip4_stride), restored.ip4.?.nodes.len);
    try std.testing.expectEqual(@as(usize, 3 * ip6_stride), restored.ip6.?.nodes.len);
    var scratch: [cache_codec.bytes_max]u8 = undefined;
    const ip4_table = try cache_codec.decode(try restored.table(.ip4, &scratch));
    try std.testing.expectEqual(@as(u16, 5), ip4_table.count);
    const contact = try ip4_table.contact_at(4);
    try std.testing.expectEqual(@as(u16, 2004), contact.address.getPort());
    const ip6_table = try cache_codec.decode(try restored.table(.ip6, &scratch));
    try std.testing.expectEqual(@as(u16, 3), ip6_table.count);
    const empty = try decode("");
    try std.testing.expect(empty.ip4 == null and empty.ip6 == null);
    try std.testing.expectEqual(@as(usize, 0), (try empty.table(.ip4, &scratch)).len);
}

test "DHT node state: hostile state is rejected or filtered without trusting contacts" {
    const hostile = [_][]const u8{
        "",
        "de",
        "i1e",
        "d7:node-id3:abce",
        "d5:nodes26:aaaaaaaaaaaaaaaaaaaaaaaaaae",
        "d7:node-id20:aaaaaaaaaaaaaaaaaaaa5:nodes25:aaaaaaaaaaaaaaaaaaaaaaaaae",
        "d7:node-idi1ee",
        "d7:node-id20:aaaaaaaaaaaaaaaaaaaa",
        "llllllllllllllllllllllllllllllllle",
    };
    for (hostile[1..], 0..) |source, index| {
        const result = decode(source);
        if (index == 0) {
            const value = try result;
            try std.testing.expect(value.ip4 == null);
            continue;
        }
        try std.testing.expectError(error.InvalidDhtState, result);
    }
    var source: [128]u8 = undefined;
    var writer: Io.Writer = .fixed(&source);
    try writer.writeAll("d7:node-id20:");
    try writer.writeAll(&@as([20]u8, @splat(0xaa)));
    try writer.writeAll("5:nodes52:");
    try writer.writeAll(&@as([20]u8, @splat(0xaa)));
    try writer.writeAll(&[_]u8{ 127, 0, 0, 1, 0x1f, 0x90 });
    try writer.writeAll(&@as([20]u8, @splat(0xbb)));
    try writer.writeAll(&[_]u8{ 127, 0, 0, 1, 0, 0 });
    try writer.writeByte('e');
    const restored = try decode(writer.buffered());
    var scratch: [cache_codec.bytes_max]u8 = undefined;
    const table = try cache_codec.decode(try restored.table(.ip4, &scratch));
    try std.testing.expectEqual(@as(u16, 0), table.count);
    var oversized: [state_bytes_max + 1]u8 = undefined;
    try std.testing.expectError(error.DhtStateTooLarge, decode(&oversized));
}
