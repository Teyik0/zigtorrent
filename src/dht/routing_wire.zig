const std = @import("std");
const bencode = @import("../bencode.zig");
const message = @import("message.zig");
const Io = std.Io;

pub const Kind = enum { ping, find_node };
pub const Query = struct {
    kind: Kind,
    id: [20]u8,
    transaction: [8]u8,
    ipv6: bool,
    target: ?[20]u8 = null,
    read_only: bool = false,
};
pub const Success = struct {
    id: [20]u8,
    contacts: []const message.Contact,
    observed_address: ?Io.net.IpAddress = null,
};
pub const Reply = union(enum) { success: Success, failure: u16 };
pub const Workspace = struct {
    nodes: [256]bencode.Node = undefined,
    contacts: [16]message.Contact = undefined,
};

pub fn encode(options: Query, output: []u8) ![]const u8 {
    var writer: Io.Writer = .fixed(output[0..@min(output.len, 256)]);
    try writer.writeAll("d1:ad2:id20:");
    try writer.writeAll(&options.id);
    if (options.kind == .find_node) {
        try writer.writeAll("6:target20:");
        const target = options.target orelse options.id;
        try writer.writeAll(&target);
        try writer.writeAll("4:wantl2:");
        try writer.writeAll(if (options.ipv6) "n6" else "n4");
        try writer.writeByte('e');
    }
    try writer.writeAll("e1:q");
    try writer.writeAll(if (options.kind == .ping) "4:ping" else "9:find_node");
    if (options.read_only) try writer.writeAll("2:roi1e");
    try writer.writeAll("1:t8:");
    try writer.writeAll(&options.transaction);
    try writer.writeAll("1:y1:qe");
    return output[0..writer.end];
}

pub fn decode(parsed: message.Envelope, kind: Kind, output: []message.Contact) !Reply {
    const bounded = output[0..@min(output.len, 16)];
    const tree = parsed.tree;
    const tag = try string(tree, tree.root_index, "y");
    if (std.mem.eql(u8, tag, "e")) return .{ .failure = try failure(tree) };
    if (!std.mem.eql(u8, tag, "r")) return error.UnexpectedDhtMessage;
    const index = tree.get(tree.root_index, "r") orelse return error.InvalidDhtResponse;
    const id = try string(tree, index, "id");
    if (id.len != 20) return error.InvalidDhtNodeId;
    var count: usize = 0;
    var found = kind == .ping;
    if (kind == .find_node) {
        for ([_][]const u8{ "nodes", "nodes6" }, 0..) |key, family| {
            if (tree.get(index, key) == null) continue;
            found = true;
            const bytes = try string(tree, index, key);
            count += try contacts(bytes, family == 1, bounded[count..]);
        }
    }
    if (!found) return error.InvalidDhtResponse;
    const observed = if (tree.get(tree.root_index, "ip") != null)
        message.compact(try string(tree, tree.root_index, "ip")) catch null
    else
        null;
    return .{ .success = .{
        .id = id[0..20].*,
        .contacts = bounded[0..count],
        .observed_address = observed,
    } };
}

fn string(tree: bencode.Tree, index: bencode.NodeIndex, key: []const u8) ![]const u8 {
    const child = tree.get(index, key) orelse return error.InvalidDhtResponse;
    const node = tree.get_node(child) orelse return error.InvalidDhtResponse;
    if (node.data != .string) return error.InvalidDhtResponse;
    return tree.bytes(node.data.string) orelse return error.InvalidDhtResponse;
}

fn contacts(source: []const u8, ipv6: bool, output: []message.Contact) !usize {
    const stride: usize = if (ipv6) 38 else 26;
    if (source.len % stride != 0) return error.InvalidDhtContacts;
    const count = source.len / stride;
    if (count > output.len) return error.TooManyDhtNodes;
    for (output[0..count], 0..) |*contact, index| {
        const bytes = source[index * stride ..][0..stride];
        contact.* = .{ .id = bytes[0..20].*, .address = try message.compact(bytes[20..]) };
    }
    return count;
}

fn failure(tree: bencode.Tree) !u16 {
    const index = tree.get(tree.root_index, "e") orelse return error.InvalidDhtResponse;
    const list = tree.get_node(index) orelse return error.InvalidDhtResponse;
    if (list.data != .list or list.child_count != 2) return error.InvalidDhtResponse;
    const code = tree.get_node(list.first_child) orelse return error.InvalidDhtResponse;
    if (code.data != .integer or code.data.integer < 0 or code.data.integer > 65535) {
        return error.InvalidDhtResponse;
    }
    const text = tree.get_node(code.next_sibling) orelse return error.InvalidDhtResponse;
    if (text.data != .string) return error.InvalidDhtResponse;
    if ((tree.bytes(text.data.string) orelse return error.InvalidDhtResponse).len > 256) {
        return error.InvalidDhtResponse;
    }
    return @intCast(code.data.integer);
}

test "DHT routing wire: reachable queries preserve binary transaction and exact target" {
    const id = "abcdefghijklmnopqrst".*;
    const transaction = "\x00\x01\x02\x03\xfc\xfd\xfe\xff".*;
    var output: [256]u8 = undefined;
    var nodes: [64]bencode.Node = undefined;
    for ([_]Kind{ .ping, .find_node }) |kind| {
        const encoded = try encode(.{
            .id = id,
            .kind = kind,
            .transaction = transaction,
            .ipv6 = true,
        }, &output);
        const parsed = try message.envelope(encoded, &nodes);
        try std.testing.expectEqualSlices(u8, &transaction, parsed.transaction);
        try std.testing.expect(parsed.tree.get(parsed.tree.root_index, "ro") == null);
        if (kind == .find_node) {
            const args = parsed.tree.get(parsed.tree.root_index, "a").?;
            try std.testing.expectEqualSlices(u8, &id, try string(parsed.tree, args, "target"));
            const want = parsed.tree.get(args, "want").?;
            const item = parsed.tree.get_node(parsed.tree.get_node(want).?.first_child).?;
            try std.testing.expectEqualStrings("n6", parsed.tree.bytes(item.data.string).?);
        }
    }
}

test "DHT routing wire: find node replies require no get peers token" {
    var workspace: Workspace = .{};
    const empty = "d1:rd2:id20:abcdefghijklmnopqrst5:nodes0:e1:t8:123456781:y1:re";
    const parsed = try message.envelope(empty, &workspace.nodes);
    const decoded = try decode(parsed, .find_node, &workspace.contacts);
    try std.testing.expectEqual(@as(usize, 0), decoded.success.contacts.len);
    try std.testing.expectError(error.InvalidDhtResponse, decode(try message.envelope(
        "d1:rd2:id20:abcdefghijklmnopqrste1:t8:123456781:y1:re",
        &workspace.nodes,
    ), .find_node, &workspace.contacts));
    const remote_error = try decode(try message.envelope(
        "d1:eli204e7:unknowne1:t8:123456781:y1:ee",
        &workspace.nodes,
    ), .ping, &workspace.contacts);
    try std.testing.expectEqual(@as(u16, 204), remote_error.failure);
    for (0..empty.len) |length| {
        if (message.envelope(empty[0..length], &workspace.nodes)) |_| {
            return error.TruncatedAccepted;
        } else |_| {}
    }
}

test "DHT routing wire: bounded response fuzz" {
    try std.testing.fuzz({}, fuzz_wire, .{});
}

fn fuzz_wire(_: void, smith: *std.testing.Smith) !void {
    var workspace: Workspace = .{};
    var source: [4097]u8 = undefined;
    const vector = "d1:rd2:id20:abcdefghijklmnopqrst5:nodes0:e1:t8:123456781:y1:re";
    const mode = smith.index(3);
    const length = if (mode == 0) smith.index(source.len + 1) else vector.len;
    if (mode == 0) {
        for (source[0..length]) |*byte| byte.* = smith.value(u8);
    } else {
        @memcpy(source[0..length], vector);
        if (mode == 1) source[smith.index(length)] = smith.value(u8);
    }
    const parsed = message.envelope(source[0..length], &workspace.nodes) catch return;
    const reply = decode(parsed, .find_node, &workspace.contacts) catch return;
    if (reply == .success) {
        try std.testing.expect(reply.success.contacts.len <= workspace.contacts.len);
        for (reply.success.contacts) |contact| try message.validate_address(contact.address);
    }
}

test "DHT routing wire: contact capacity and malformed compact endpoints remain bounded" {
    var workspace: Workspace = .{};
    var source: [1024]u8 = undefined;
    var writer: Io.Writer = .fixed(&source);
    try writer.writeAll("d1:rd2:id20:abcdefghijklmnopqrst5:nodes442:");
    for (0..17) |i| {
        try writer.splatByteAll(@intCast(i + 1), 20);
        try writer.writeAll("\x7f\x00\x00\x01\x1a\xe1");
    }
    try writer.writeAll("e1:t8:123456781:y1:re");
    const parsed = try message.envelope(writer.buffered(), &workspace.nodes);
    var oversized_output: [32]message.Contact = undefined;
    try std.testing.expectError(error.TooManyDhtNodes, decode(
        parsed,
        .find_node,
        &oversized_output,
    ));
    const malformed = "d1:rd2:id20:abcdefghijklmnopqrst5:nodes1:xe1:t8:123456781:y1:re";
    try std.testing.expectError(error.InvalidDhtContacts, decode(
        try message.envelope(malformed, &workspace.nodes),
        .find_node,
        &workspace.contacts,
    ));
}

test "DHT routing wire: read only queries signal BEP43 at top level" {
    var output: [256]u8 = undefined;
    const packet = try encode(.{
        .kind = .ping,
        .id = @splat(1),
        .transaction = @splat(2),
        .ipv6 = false,
        .read_only = true,
    }, &output);
    var nodes: [32]bencode.Node = undefined;
    const parsed = try message.envelope(packet, &nodes);
    const index = parsed.tree.get(parsed.tree.root_index, "ro") orelse
        return error.MissingReadOnly;
    const node = parsed.tree.get_node(index) orelse return error.MissingReadOnly;
    try std.testing.expectEqual(@as(i64, 1), node.data.integer);
}

test "DHT routing wire: libtorrent bootstrap replies with unsorted keys decode" {
    const reply = "d2:ip6:\x05\x33\x06\xd2\xe0\x6f1:rd2:id20:abcdefghij0123456789" ++
        "e1:t8:abcdefgh1:y1:r1:v4:LT\x01\x02e";
    var nodes: [32]bencode.Node = undefined;
    const parsed = try message.envelope(reply, &nodes);
    try std.testing.expectEqualStrings("abcdefgh", parsed.transaction);
    var contacts_output: [16]message.Contact = undefined;
    const success = (try decode(parsed, .ping, &contacts_output)).success;
    try std.testing.expectEqualStrings("abcdefghij0123456789", &success.id);
    const observed = success.observed_address orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u16, 57455), observed.getPort());
    var duplicate_nodes: [32]bencode.Node = undefined;
    try std.testing.expectError(error.DuplicateKey, message.envelope(
        "d1:t2:aa1:y1:r1:t2:bbe",
        &duplicate_nodes,
    ));
}
