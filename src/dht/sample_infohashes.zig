const std = @import("std");
const Io = std.Io;
const bencode = @import("../bencode.zig");
const message = @import("message.zig");

pub const samples_max = 20;
pub const interval_s_max: u32 = 21600;
pub const interval_s_default: u32 = interval_s_max;

pub const Query = struct {
    id: [20]u8,
    target: [20]u8,
    transaction: [4]u8,
    ipv6: bool,
    token: []const u8 = "",
};

pub fn encode_query(options: Query, output: []u8) Io.Writer.Error![]const u8 {
    std.debug.assert(options.token.len <= message.token_bytes_max);
    var writer: Io.Writer = .fixed(output);
    try writer.writeAll("d1:ad2:id20:");
    try writer.writeAll(&options.id);
    try writer.writeAll("6:target20:");
    try writer.writeAll(&options.target);
    if (options.token.len != 0) {
        try writer.print("5:token{d}:", .{options.token.len});
        try writer.writeAll(options.token);
    }
    try writer.writeAll("4:wantl2:");
    try writer.writeAll(if (options.ipv6) "n6" else "n4");
    try writer.writeAll("ee1:q17:sample_infohashes2:roi1e1:t4:");
    try writer.writeAll(&options.transaction);
    try writer.writeAll("1:y1:qe");
    return output[0..writer.end];
}

pub fn write_interval(writer: *Io.Writer, interval_s: u32) Io.Writer.Error!void {
    std.debug.assert(interval_s <= interval_s_max);
    try writer.print("8:intervali{d}e", .{interval_s});
}

pub fn write_samples(
    writer: *Io.Writer,
    total: usize,
    samples: []const [20]u8,
) Io.Writer.Error!void {
    std.debug.assert(samples.len <= total);
    try writer.print("3:numi{d}e7:samples{d}:", .{ total, samples.len * 20 });
    for (samples) |sample| try writer.writeAll(&sample);
}

pub fn fields_bytes_max(samples_len: usize) usize {
    return "3:numi".len + 20 + "7:samples".len + 6 + samples_len * 20;
}

pub fn write_token(writer: *Io.Writer, token: []const u8) Io.Writer.Error!void {
    std.debug.assert(token.len <= message.token_bytes_max);
    try writer.print("5:token{d}:", .{token.len});
    try writer.writeAll(token);
}

pub const Samples = struct {
    id: [20]u8,
    interval_s: u32,
    total: u64,
    samples: []const [20]u8,
    contacts: []const message.Contact,
    token: []const u8,
};
pub const Response = union(enum) { success: Samples, failure: message.Failure };

pub fn decode_response(parsed: message.Envelope, contacts: []message.Contact) !Response {
    const tree = parsed.tree;
    const kind = try string(tree, tree.root_index, "y");
    if (std.mem.eql(u8, kind, "e")) return .{ .failure = try message.failure(tree) };
    if (!std.mem.eql(u8, kind, "r")) return error.UnexpectedDhtMessage;
    const index = tree.get(tree.root_index, "r") orelse return error.InvalidDhtResponse;
    const id = try string(tree, index, "id");
    if (id.len != 20) return error.InvalidDhtNodeId;
    const interval_s = try integer(tree, index, "interval");
    if (interval_s < 0 or interval_s > interval_s_max) return error.InvalidDhtSamples;
    const total = try integer(tree, index, "num");
    if (total < 0) return error.InvalidDhtSamples;
    const bytes = try string(tree, index, "samples");
    if (bytes.len % 20 != 0 or bytes.len / 20 > total) return error.InvalidDhtSamples;
    const token = if (tree.get(index, "token") == null) "" else try string(tree, index, "token");
    if (token.len > message.token_bytes_max) return error.DhtTokenTooLarge;
    var contacts_len: usize = 0;
    for ([_][]const u8{ "nodes", "nodes6" }, 0..) |key, family| {
        if (tree.get(index, key) == null) continue;
        contacts_len += try message.contacts(
            try string(tree, index, key),
            family == 1,
            contacts[contacts_len..],
        );
    }
    return .{ .success = .{
        .id = id[0..20].*,
        .token = token,
        .interval_s = @intCast(interval_s),
        .total = @intCast(total),
        .samples = std.mem.bytesAsSlice([20]u8, bytes),
        .contacts = contacts[0..contacts_len],
    } };
}

fn string(tree: bencode.Tree, index: bencode.NodeIndex, key: []const u8) ![]const u8 {
    const child = tree.get(index, key) orelse return error.InvalidDhtResponse;
    const node = tree.get_node(child) orelse return error.InvalidDhtResponse;
    if (node.data != .string) return error.InvalidDhtResponse;
    return tree.bytes(node.data.string) orelse return error.InvalidDhtResponse;
}

fn integer(tree: bencode.Tree, index: bencode.NodeIndex, key: []const u8) !i64 {
    const child = tree.get(index, key) orelse return error.InvalidDhtResponse;
    const node = tree.get_node(child) orelse return error.InvalidDhtResponse;
    if (node.data != .integer) return error.InvalidDhtResponse;
    return node.data.integer;
}

test "BEP51 codec: canonical query and bounded response decode" {
    var output: [256]u8 = undefined;
    const query = try encode_query(.{
        .id = "abcdefghijklmnopqrst".*,
        .target = "01234567890123456789".*,
        .transaction = "test".*,
        .ipv6 = true,
    }, &output);
    try std.testing.expectEqualStrings(
        "d1:ad2:id20:abcdefghijklmnopqrst6:target20:01234567890123456789" ++
            "4:wantl2:n6ee1:q17:sample_infohashes2:roi1e1:t4:test1:y1:qe",
        query,
    );
    var encoded: [512]u8 = undefined;
    var writer: Io.Writer = .fixed(&encoded);
    try writer.writeAll("d1:rd2:id20:abcdefghijklmnopqrst");
    try write_interval(&writer, 60);
    try writer.writeAll("5:nodes0:");
    const samples = [_][20]u8{ @splat(1), @splat(2) };
    try write_samples(&writer, 9, &samples);
    try writer.writeAll("e1:t4:test1:y1:re");
    var nodes: [64]bencode.Node = undefined;
    const response = try decode_response(try message.envelope(writer.buffered(), &nodes), &.{});
    try std.testing.expectEqual(@as(u32, 60), response.success.interval_s);
    try std.testing.expectEqual(@as(u64, 9), response.success.total);
    try std.testing.expectEqual(@as(usize, 2), response.success.samples.len);
    try std.testing.expectEqualSlices(u8, &samples[1], &response.success.samples[1]);
}

test "BEP51 codec: hostile intervals counts and sample lengths reject" {
    const cases = [_][]const u8{
        "d1:rd2:id20:abcdefghijklmnopqrst8:intervali21601e3:numi0e7:samples0:e1:t1:a1:y1:re",
        "d1:rd2:id20:abcdefghijklmnopqrst8:intervali-1e3:numi0e7:samples0:e1:t1:a1:y1:re",
        "d1:rd2:id20:abcdefghijklmnopqrst8:intervali1e3:numi-1e7:samples0:e1:t1:a1:y1:re",
        "d1:rd2:id20:abcdefghijklmnopqrst8:intervali1e3:numi1e7:samples3:abce1:t1:a1:y1:re",
        "d1:rd2:id20:abcdefghijklmnopqrst8:intervali1e3:numi0e7:samples20:" ++
            "01234567890123456789e1:t1:a1:y1:re",
    };
    var nodes: [64]bencode.Node = undefined;
    for (cases) |case| {
        try std.testing.expectError(
            error.InvalidDhtSamples,
            decode_response(try message.envelope(case, &nodes), &.{}),
        );
    }
    const missing = "d1:rd2:id20:abcdefghijklmnopqrst3:numi0e7:samples0:e1:t1:a1:y1:re";
    try std.testing.expectError(
        error.InvalidDhtResponse,
        decode_response(try message.envelope(missing, &nodes), &.{}),
    );
}
