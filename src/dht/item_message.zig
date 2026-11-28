const std = @import("std");
const Io = std.Io;
const bencode = @import("../bencode.zig");
const message = @import("message.zig");
const mutable_item = @import("mutable_item.zig");

pub const Get = struct {
    id: [20]u8,
    target: [20]u8,
    transaction: [4]u8,
    ipv6: bool,
    seq: ?i64 = null,
    token: []const u8 = "",
};

pub fn encode_get(options: Get, output: []u8) ![]const u8 {
    var writer: Io.Writer = .fixed(output);
    try writer.writeAll("d1:ad2:id20:");
    try writer.writeAll(&options.id);
    if (options.seq) |seq| {
        if (seq < 0) return error.DhtItemSequenceInvalid;
        try writer.print("3:seqi{d}e", .{seq});
    }
    try writer.writeAll("6:target20:");
    try writer.writeAll(&options.target);
    if (options.token.len > message.token_bytes_max) return error.DhtTokenTooLarge;
    if (options.token.len != 0) {
        try writer.print("5:token{d}:", .{options.token.len});
        try writer.writeAll(options.token);
    }
    try writer.writeAll("4:wantl2:");
    try writer.writeAll(if (options.ipv6) "n6" else "n4");
    try writer.writeAll("ee1:q3:get2:roi1e1:t4:");
    try writer.writeAll(&options.transaction);
    try writer.writeAll("1:y1:qe");
    return output[0..writer.end];
}

pub const Signing = struct {
    key: [mutable_item.key_bytes]u8,
    signature: [mutable_item.signature_bytes]u8,
    seq: i64,
    salt: []const u8 = "",
    cas: ?i64 = null,
};

pub const Put = struct {
    id: [20]u8,
    token: []const u8,
    value: []const u8,
    transaction: [4]u8,
    signing: ?Signing = null,
};

pub fn encode_put(options: Put, output: []u8) ![]const u8 {
    if (options.token.len > message.token_bytes_max) return error.DhtTokenTooLarge;
    if (options.value.len > mutable_item.value_bytes_max) return error.DhtItemValueTooLarge;
    var writer: Io.Writer = .fixed(output);
    try writer.writeAll("d1:ad");
    if (options.signing) |signing| {
        if (signing.salt.len > mutable_item.salt_bytes_max) return error.DhtItemSaltTooLarge;
        if (signing.seq < 0) return error.DhtItemSequenceInvalid;
        if (signing.cas) |cas| try writer.print("3:casi{d}e", .{cas});
    }
    try writer.writeAll("2:id20:");
    try writer.writeAll(&options.id);
    if (options.signing) |signing| {
        try writer.writeAll("1:k32:");
        try writer.writeAll(&signing.key);
        if (signing.salt.len != 0) {
            try writer.print("4:salt{d}:", .{signing.salt.len});
            try writer.writeAll(signing.salt);
        }
        try writer.print("3:seqi{d}e3:sig64:", .{signing.seq});
        try writer.writeAll(&signing.signature);
    }
    try writer.print("5:token{d}:", .{options.token.len});
    try writer.writeAll(options.token);
    try writer.writeAll("1:v");
    try writer.writeAll(options.value);
    try writer.writeAll("e1:q3:put2:roi1e1:t4:");
    try writer.writeAll(&options.transaction);
    try writer.writeAll("1:y1:qe");
    return output[0..writer.end];
}

pub const Value = struct {
    value: []const u8,
    seq: ?i64,
    key: ?[mutable_item.key_bytes]u8,
    signature: ?[mutable_item.signature_bytes]u8,
};
pub const Found = struct {
    id: [20]u8,
    token: []const u8,
    contacts: []const message.Contact,
    item: ?Value,
};
pub const Response = union(enum) { success: Found, failure: message.Failure };
pub const Expect = struct {
    target: [20]u8,
    salt: []const u8 = "",
    contacts: []message.Contact,
};

pub fn decode_get(parsed: message.Envelope, expect: Expect) !Response {
    const tree = parsed.tree;
    const kind = try string(tree, tree.root_index, "y");
    if (std.mem.eql(u8, kind, "e")) return .{ .failure = try message.failure(tree) };
    if (!std.mem.eql(u8, kind, "r")) return error.UnexpectedDhtMessage;
    const index = tree.get(tree.root_index, "r") orelse return error.InvalidDhtResponse;
    const id = try string(tree, index, "id");
    if (id.len != 20) return error.InvalidDhtNodeId;
    const token = try string(tree, index, "token");
    if (token.len > message.token_bytes_max) return error.DhtTokenTooLarge;
    var contacts_len: usize = 0;
    for ([_][]const u8{ "nodes", "nodes6" }, 0..) |key, family| {
        if (tree.get(index, key) == null) continue;
        contacts_len += try message.contacts(
            try string(tree, index, key),
            family == 1,
            expect.contacts[contacts_len..],
        );
    }
    return .{ .success = .{
        .id = id[0..20].*,
        .token = token,
        .contacts = expect.contacts[0..contacts_len],
        .item = try decode_value(tree, index, expect),
    } };
}

fn decode_value(tree: bencode.Tree, index: bencode.NodeIndex, expect: Expect) !?Value {
    const seq = try integer_optional(tree, index, "seq");
    const value_index = tree.get(index, "v") orelse {
        if (seq != null and seq.? < 0) return error.DhtItemSequenceInvalid;
        return if (seq == null) null else .{
            .value = "",
            .seq = seq,
            .key = null,
            .signature = null,
        };
    };
    const node = tree.get_node(value_index) orelse return error.InvalidDhtResponse;
    const value = tree.bytes(node.raw) orelse return error.InvalidDhtResponse;
    if (value.len > mutable_item.value_bytes_max) return error.DhtItemValueTooLarge;
    if (tree.get(index, "k") == null) {
        const target = mutable_item.immutable_target(value);
        if (!std.mem.eql(u8, &target, &expect.target)) return error.DhtItemTargetMismatch;
        return .{ .value = value, .seq = null, .key = null, .signature = null };
    }
    const key = try fixed(mutable_item.key_bytes, tree, index, "k");
    const signature = try fixed(mutable_item.signature_bytes, tree, index, "sig");
    const sequence = seq orelse return error.InvalidDhtResponse;
    if (expect.salt.len > mutable_item.salt_bytes_max) return error.DhtItemSaltTooLarge;
    const target = mutable_item.mutable_target(key, expect.salt);
    if (!std.mem.eql(u8, &target, &expect.target)) return error.DhtItemTargetMismatch;
    try mutable_item.verify(.{
        .key = key,
        .signature = signature,
        .signed = .{ .salt = expect.salt, .seq = sequence, .value = value },
    });
    return .{ .value = value, .seq = sequence, .key = key, .signature = signature };
}

fn fixed(
    comptime length: usize,
    tree: bencode.Tree,
    index: bencode.NodeIndex,
    key: []const u8,
) ![length]u8 {
    const bytes = try string(tree, index, key);
    if (bytes.len != length) return error.InvalidDhtResponse;
    return bytes[0..length].*;
}

fn string(tree: bencode.Tree, index: bencode.NodeIndex, key: []const u8) ![]const u8 {
    const child = tree.get(index, key) orelse return error.InvalidDhtResponse;
    const node = tree.get_node(child) orelse return error.InvalidDhtResponse;
    if (node.data != .string) return error.InvalidDhtResponse;
    return tree.bytes(node.data.string) orelse return error.InvalidDhtResponse;
}

fn integer_optional(tree: bencode.Tree, index: bencode.NodeIndex, key: []const u8) !?i64 {
    const child = tree.get(index, key) orelse return null;
    const node = tree.get_node(child) orelse return error.InvalidDhtResponse;
    if (node.data != .integer) return error.InvalidDhtResponse;
    return node.data.integer;
}

pub const PutResponse = message.AnnounceResponse;

pub fn decode_put(parsed: message.Envelope) !PutResponse {
    return message.decode_announce(parsed);
}

const test_id = "abcdefghijklmnopqrst".*;

test "BEP44 item codec: canonical get and put queries keep sorted keys" {
    var output: [1500]u8 = undefined;
    const target = mutable_item.immutable_target("12:Hello World!");
    const get = try encode_get(.{
        .id = test_id,
        .target = target,
        .transaction = "test".*,
        .ipv6 = false,
        .seq = 3,
    }, &output);
    var nodes: [64]bencode.Node = undefined;
    const parsed = try message.envelope(get, &nodes);
    const arguments = parsed.tree.get(parsed.tree.root_index, "a").?;
    try std.testing.expectEqual(@as(?i64, 3), try integer_optional(parsed.tree, arguments, "seq"));
    const key_pair = try std.crypto.sign.Ed25519.KeyPair.generateDeterministic(@splat(1));
    const signature = try mutable_item.sign(key_pair, .{ .salt = "s", .seq = 2, .value = "i1e" });
    const put = try encode_put(.{
        .id = test_id,
        .token = "tok",
        .value = "i1e",
        .transaction = "test".*,
        .signing = .{
            .key = key_pair.public_key.toBytes(),
            .signature = signature,
            .seq = 2,
            .salt = "s",
            .cas = 1,
        },
    }, &output);
    _ = try message.envelope(put, &nodes);
    const long: [mutable_item.value_bytes_max + 1]u8 = @splat('x');
    try std.testing.expectError(error.DhtItemValueTooLarge, encode_put(.{
        .id = test_id,
        .token = "",
        .value = &long,
        .transaction = "test".*,
    }, &output));
}

test "BEP44 item codec: responses are verified against target key and signature" {
    const key_pair = try std.crypto.sign.Ed25519.KeyPair.generateDeterministic(@splat(2));
    const key = key_pair.public_key.toBytes();
    const signature = try mutable_item.sign(key_pair, .{ .salt = "", .seq = 4, .value = "1:x" });
    var encoded: [512]u8 = undefined;
    var writer: Io.Writer = .fixed(&encoded);
    try writer.writeAll("d1:rd2:id20:abcdefghijklmnopqrst1:k32:");
    try writer.writeAll(&key);
    try writer.writeAll("5:nodes0:3:seqi4e3:sig64:");
    try writer.writeAll(&signature);
    try writer.writeAll("5:token2:ab1:v1:xe1:t4:test1:y1:re");
    var nodes: [64]bencode.Node = undefined;
    const target = mutable_item.mutable_target(key, "");
    const response = try decode_get(try message.envelope(writer.buffered(), &nodes), .{
        .target = target,
        .contacts = &.{},
    });
    const item = response.success.item.?;
    try std.testing.expectEqualStrings("1:x", item.value);
    try std.testing.expectEqual(@as(?i64, 4), item.seq);
    try std.testing.expectError(error.DhtItemTargetMismatch, decode_get(
        try message.envelope(writer.buffered(), &nodes),
        .{ .target = target, .salt = "other", .contacts = &.{} },
    ));
    encoded[writer.end - 18] = 'y';
    try std.testing.expectError(error.DhtItemSignatureInvalid, decode_get(
        try message.envelope(writer.buffered(), &nodes),
        .{ .target = target, .contacts = &.{} },
    ));
    const immutable = "d1:rd2:id20:abcdefghijklmnopqrst5:token0:1:v12:Hello World!e" ++
        "1:t4:test1:y1:re";
    const plain = try decode_get(try message.envelope(immutable, &nodes), .{
        .target = mutable_item.immutable_target("12:Hello World!"),
        .contacts = &.{},
    });
    try std.testing.expectEqualStrings("12:Hello World!", plain.success.item.?.value);
    try std.testing.expectError(error.DhtItemTargetMismatch, decode_get(
        try message.envelope(immutable, &nodes),
        .{ .target = @splat(0), .contacts = &.{} },
    ));
    for (0..immutable.len) |length| {
        const truncated = message.envelope(immutable[0..length], &nodes) catch continue;
        _ = decode_get(truncated, .{ .target = @splat(0), .contacts = &.{} }) catch continue;
        return error.TruncatedAccepted;
    }
}
