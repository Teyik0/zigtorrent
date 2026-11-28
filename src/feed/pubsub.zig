const std = @import("std");
const Io = std.Io;
const bencode = @import("../bencode.zig");
const mutable_item = @import("../dht/mutable_item.zig");

pub const message_bytes_max = 1500;
pub const message_nodes_max = 256;
pub const topic_key = "c";
pub const home_bucket_nodes_min = 8;
pub const bucket_nodes_k = 1;
pub const forward_nodes_max = 160;

pub const Topic = [20]u8;

pub fn topic(key: [mutable_item.key_bytes]u8, salt: []const u8) Topic {
    return mutable_item.mutable_target(key, salt);
}

pub fn bootstrap_info_hash(value: Topic) [20]u8 {
    return value;
}

pub fn bucket_capacity(shared_prefix_bits: u8, home_prefix_bits: u8) u8 {
    std.debug.assert(shared_prefix_bits <= 160 and home_prefix_bits <= 160);
    if (shared_prefix_bits >= home_prefix_bits) return home_bucket_nodes_min;
    if (shared_prefix_bits + 1 == home_prefix_bits) return home_bucket_nodes_min;
    return bucket_nodes_k;
}

const Parsed = struct {
    tree: bencode.Tree,
    insertion: usize,
    topic_span: ?bencode.Span,
    topic_raw: ?bencode.Span,
};

fn parse_message(source: []const u8, nodes: []bencode.Node) !Parsed {
    if (source.len > message_bytes_max) return error.TopicMessageTooLarge;
    const tree = bencode.parse_with_buffer(source, nodes, .{}) catch
        return error.InvalidTopicMessage;
    const root = tree.root() orelse return error.InvalidTopicMessage;
    if (root.data != .dict) return error.InvalidTopicMessage;
    var result: Parsed = .{
        .tree = tree,
        .insertion = source.len - 1,
        .topic_span = null,
        .topic_raw = null,
    };
    var current = root.first_child;
    var placed = false;
    for (0..root.child_count) |_| {
        const child = tree.get_node(current) orelse return error.InvalidTopicMessage;
        const key = tree.bytes(child.key) orelse return error.InvalidTopicMessage;
        const order = std.mem.order(u8, key, topic_key);
        if (order == .eq) {
            if (child.data != .string) return error.InvalidTopic;
            result.topic_span = child.data.string;
            result.topic_raw = .{ .start = key_start(child), .end = child.raw.end };
        }
        if (order == .gt and !placed) {
            result.insertion = key_start(child);
            placed = true;
        }
        current = child.next_sibling;
    }
    return result;
}

fn key_start(node: bencode.Node) u32 {
    const length = node.key.end - node.key.start;
    return node.key.start - 1 - std.math.log10_int(@max(length, 1)) - 1;
}

pub fn with_topic(message: []const u8, value: Topic, output: []u8) ![]const u8 {
    var nodes: [message_nodes_max]bencode.Node = undefined;
    const parsed = try parse_message(message, &nodes);
    if (parsed.topic_span != null) return error.TopicAlreadyPresent;
    const field = "1:c20:";
    const length = message.len + field.len + value.len;
    if (output.len < length) return error.BufferTooSmall;
    if (length > message_bytes_max) return error.TopicMessageTooLarge;
    const head = message[0..parsed.insertion];
    @memcpy(output[0..head.len], head);
    @memcpy(output[head.len..][0..field.len], field);
    @memcpy(output[head.len + field.len ..][0..value.len], &value);
    const tail = message[parsed.insertion..];
    @memcpy(output[length - tail.len .. length], tail);
    return output[0..length];
}

pub const Split = struct {
    topic: Topic,
    message: []const u8,
};

pub fn split_topic(message: []const u8, output: []u8) !Split {
    var nodes: [message_nodes_max]bencode.Node = undefined;
    const parsed = try parse_message(message, &nodes);
    const span = parsed.topic_span orelse return error.MissingTopic;
    const bytes = parsed.tree.bytes(span) orelse return error.InvalidTopic;
    if (bytes.len != 20) return error.InvalidTopic;
    const raw = parsed.topic_raw.?;
    const removed = raw.end - raw.start;
    const length = message.len - removed;
    if (output.len < length) return error.BufferTooSmall;
    @memcpy(output[0..raw.start], message[0..raw.start]);
    @memcpy(output[raw.start..length], message[raw.end..]);
    return .{ .topic = bytes[0..20].*, .message = output[0..length] };
}

pub const QueryKind = enum { ping, find_node, get, put };

pub const Admission = struct {
    kind: QueryKind,
    topic: Topic,
};

pub fn admit_query(message: []const u8, expected: Topic) !Admission {
    var nodes: [message_nodes_max]bencode.Node = undefined;
    const parsed = try parse_message(message, &nodes);
    const tree = parsed.tree;
    const span = parsed.topic_span orelse return error.MissingTopic;
    const value = tree.bytes(span) orelse return error.InvalidTopic;
    if (value.len != 20) return error.InvalidTopic;
    if (!std.mem.eql(u8, value, &expected)) return error.TopicMismatch;
    if (!std.mem.eql(u8, try string(tree, tree.root_index, "y"), "q")) {
        return error.NotTopicQuery;
    }
    const name = try string(tree, tree.root_index, "q");
    const kind = std.meta.stringToEnum(QueryKind, name) orelse {
        if (std.mem.eql(u8, name, "get_peers") or std.mem.eql(u8, name, "announce_peer")) {
            return error.ProhibitedTopicQuery;
        }
        return error.UnknownTopicQuery;
    };
    const arguments = tree.get(tree.root_index, "a") orelse return error.InvalidTopicMessage;
    switch (kind) {
        .get => {
            const target = try string(tree, arguments, "target");
            if (!std.mem.eql(u8, target, &expected)) return error.TopicItemMismatch;
        },
        .put => try admit_put(tree, arguments, expected),
        .ping, .find_node => {},
    }
    return .{ .kind = kind, .topic = expected };
}

fn admit_put(tree: bencode.Tree, arguments: bencode.NodeIndex, expected: Topic) !void {
    const key = try string(tree, arguments, "k");
    if (key.len != mutable_item.key_bytes) return error.TopicItemMismatch;
    const salt = if (tree.get(arguments, "salt") != null)
        try string(tree, arguments, "salt")
    else
        "";
    if (salt.len > mutable_item.salt_bytes_max) return error.DhtItemSaltTooLarge;
    const target = mutable_item.mutable_target(key[0..32].*, salt);
    if (!std.mem.eql(u8, &target, &expected)) return error.TopicItemMismatch;
}

fn string(tree: bencode.Tree, dictionary: bencode.NodeIndex, key: []const u8) ![]const u8 {
    const index = tree.get(dictionary, key) orelse return error.InvalidTopicMessage;
    const node = tree.get_node(index) orelse return error.InvalidTopicMessage;
    if (node.data != .string) return error.InvalidTopicMessage;
    return tree.bytes(node.data.string) orelse error.InvalidTopicMessage;
}

pub const Offer = struct {
    key: [mutable_item.key_bytes]u8,
    salt: []const u8,
    seq: i64,
    value: []const u8,
    signature: [mutable_item.signature_bytes]u8,
};

pub const Decision = enum { stale, forward };

pub const State = struct {
    topic: Topic,
    value: [mutable_item.value_bytes_max]u8 = undefined,
    value_len: u16 = 0,
    seq: ?i64 = null,
    signature: [mutable_item.signature_bytes]u8 = undefined,

    pub fn init(value: Topic) State {
        return .{ .topic = value };
    }

    pub fn latest(self: *const State) ?[]const u8 {
        if (self.seq == null) return null;
        return self.value[0..self.value_len];
    }

    pub fn offer(self: *State, update: Offer) !Decision {
        const target = mutable_item.mutable_target(update.key, update.salt);
        if (!std.mem.eql(u8, &target, &self.topic)) return error.TopicItemMismatch;
        try mutable_item.verify(.{
            .key = update.key,
            .signature = update.signature,
            .signed = .{ .salt = update.salt, .seq = update.seq, .value = update.value },
        });
        if (self.seq) |current| if (update.seq <= current) return .stale;
        @memcpy(self.value[0..update.value.len], update.value);
        self.value_len = @intCast(update.value.len);
        self.seq = update.seq;
        self.signature = update.signature;
        return .forward;
    }
};

pub fn forward_targets(
    routes: []const Io.net.IpAddress,
    origin: ?Io.net.IpAddress,
    output: []Io.net.IpAddress,
) ![]const Io.net.IpAddress {
    if (routes.len > forward_nodes_max) return error.TooManyTopicRoutes;
    var count: usize = 0;
    for (routes) |route| {
        if (origin) |source| if (route.eql(&source)) continue;
        if (count == output.len) return error.BufferTooSmall;
        output[count] = route;
        count += 1;
    }
    return output[0..count];
}

const item_message = @import("../dht/item_message.zig");
const Ed25519 = std.crypto.sign.Ed25519;
const test_id: [20]u8 = @splat(0x11);

fn test_topic() !struct { Ed25519.KeyPair, Topic } {
    const pair = try Ed25519.KeyPair.generateDeterministic(@splat(4));
    return .{ pair, topic(pair.public_key.toBytes(), "news") };
}

test "BEP50 messages: topic key is inserted in canonical order and removed again" {
    _, const value = try test_topic();
    var plain: [256]u8 = undefined;
    const get = try item_message.encode_get(.{
        .id = test_id,
        .target = value,
        .transaction = "aa00".*,
        .ipv6 = false,
        .seq = 3,
    }, &plain);
    var output: [512]u8 = undefined;
    const tagged = try with_topic(get, value, &output);
    const expected_prefix = "d1:ad2:id20:" ++ test_id ++ "3:seqi3e6:target20:";
    try std.testing.expect(std.mem.startsWith(u8, tagged, expected_prefix));
    const marker = "ee1:c20:";
    const at = std.mem.indexOf(u8, tagged, marker).?;
    try std.testing.expectEqualSlices(u8, &value, tagged[at + marker.len ..][0..20]);
    try std.testing.expect(std.mem.endsWith(u8, tagged, "1:q3:get2:roi1e1:t4:aa001:y1:qe"));
    var nodes: [64]bencode.Node = undefined;
    _ = try bencode.parse_with_buffer(tagged, &nodes, .{});
    var stripped: [512]u8 = undefined;
    const split = try split_topic(tagged, &stripped);
    try std.testing.expectEqualSlices(u8, &value, &split.topic);
    try std.testing.expectEqualStrings(get, split.message);
    try std.testing.expectError(error.TopicAlreadyPresent, with_topic(tagged, value, &output));
    try std.testing.expectError(error.MissingTopic, split_topic(get, &stripped));
    const response = "d1:rd2:id20:" ++ test_id ++ "3:seqi1e5:token1:xe1:t2:aa1:y1:re";
    const tagged_response = try with_topic(response, value, &output);
    try std.testing.expect(std.mem.startsWith(u8, tagged_response, "d1:c20:"));
    try std.testing.expectError(error.BufferTooSmall, with_topic(response, value, output[0..8]));
}

test "BEP50 admission: only topic get and put plus routing queries are accepted" {
    const pair, const value = try test_topic();
    var plain: [1024]u8 = undefined;
    var output: [1024]u8 = undefined;
    const get = try item_message.encode_get(.{
        .id = test_id,
        .target = value,
        .transaction = "aa00".*,
        .ipv6 = false,
    }, &plain);
    const admitted = try admit_query(try with_topic(get, value, &output), value);
    try std.testing.expectEqual(QueryKind.get, admitted.kind);
    const other: Topic = @splat(9);
    try std.testing.expectError(
        error.TopicMismatch,
        admit_query(try with_topic(get, value, &output), other),
    );
    try std.testing.expectError(
        error.TopicItemMismatch,
        admit_query(try with_topic(get, other, &output), other),
    );
    const peers = "d1:ad2:id20:" ++ test_id ++ "9:info_hash20:" ++ test_id ++
        "e1:q9:get_peers1:t2:aa1:y1:qe";
    try std.testing.expectError(
        error.ProhibitedTopicQuery,
        admit_query(try with_topic(peers, value, &output), value),
    );
    const signature = try mutable_item.sign(pair, .{ .salt = "news", .seq = 1, .value = "i1e" });
    const put = try item_message.encode_put(.{
        .id = test_id,
        .token = "tok",
        .value = "i1e",
        .transaction = "bb00".*,
        .signing = .{
            .key = pair.public_key.toBytes(),
            .signature = signature,
            .seq = 1,
            .salt = "news",
        },
    }, &plain);
    const put_admitted = try admit_query(try with_topic(put, value, &output), value);
    try std.testing.expectEqual(QueryKind.put, put_admitted.kind);
    try std.testing.expectError(
        error.TopicItemMismatch,
        admit_query(try with_topic(put, other, &output), other),
    );
    try std.testing.expectError(error.InvalidTopicMessage, admit_query("i1e", value));
}

test "BEP50 state: newer verified values are forwarded and stale or forged ones are not" {
    const pair, const value = try test_topic();
    var state: State = .init(value);
    try std.testing.expect(state.latest() == null);
    const key = pair.public_key.toBytes();
    const first: Offer = .{
        .key = key,
        .salt = "news",
        .seq = 2,
        .value = "i2e",
        .signature = try mutable_item.sign(pair, .{ .salt = "news", .seq = 2, .value = "i2e" }),
    };
    try std.testing.expectEqual(Decision.forward, try state.offer(first));
    try std.testing.expectEqualStrings("i2e", state.latest().?);
    try std.testing.expectEqual(Decision.stale, try state.offer(first));
    var forged = first;
    forged.seq = 3;
    try std.testing.expectError(error.DhtItemSignatureInvalid, state.offer(forged));
    var wrong = first;
    wrong.salt = "other";
    try std.testing.expectError(error.TopicItemMismatch, state.offer(wrong));
}

test "BEP50 routing: K is one outside the home bucket and its sibling" {
    try std.testing.expectEqual(@as(u8, 8), bucket_capacity(12, 12));
    try std.testing.expectEqual(@as(u8, 8), bucket_capacity(11, 12));
    try std.testing.expectEqual(@as(u8, 1), bucket_capacity(10, 12));
    try std.testing.expectEqual(@as(u8, 1), bucket_capacity(0, 12));
    try std.testing.expectEqual(@as(u8, 8), bucket_capacity(0, 0));
    const routes = [_]Io.net.IpAddress{
        .{ .ip4 = .loopback(1) },
        .{ .ip4 = .loopback(2) },
        .{ .ip4 = .loopback(3) },
    };
    var output: [3]Io.net.IpAddress = undefined;
    const targets = try forward_targets(&routes, routes[1], &output);
    try std.testing.expectEqual(@as(usize, 2), targets.len);
    try std.testing.expectEqual(@as(u16, 3), targets[1].getPort());
    try std.testing.expectError(error.BufferTooSmall, forward_targets(&routes, null, output[0..2]));
    _, const value = try test_topic();
    try std.testing.expectEqualSlices(u8, &value, &bootstrap_info_hash(value));
}
