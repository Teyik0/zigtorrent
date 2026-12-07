const std = @import("std");
const Io = std.Io;
const bencode = @import("../bencode.zig");

pub const peers_max = 64;
pub const changes_max = 50;
pub const payload_bytes_max = 4096;
pub const Options = struct { initial: bool = true };
pub const Peer = struct { address: Io.net.IpAddress, flags: u8 };
pub const Error = bencode.ParseError || error{
    PexMessageTooLarge,
    PexInvalidMessage,
    PexInvalidField,
    PexInvalidContacts,
    PexInvalidFlags,
    PexInvalidAddress,
    PexInvalidIndex,
    PexDuplicatePeer,
    PexConflictingPeer,
    TooManyPexPeers,
};

pub const Contacts = struct {
    bytes: []const u8 = &.{},
    flags: []const u8 = &.{},
    ipv6: bool = false,

    pub fn count(self: Contacts) usize {
        return self.bytes.len / self.stride();
    }

    pub fn get(self: Contacts, index: usize) Error!Peer {
        if (self.bytes.len % self.stride() != 0) return error.PexInvalidContacts;
        if (index >= self.count()) return error.PexInvalidIndex;
        if (self.flags.len != 0 and self.flags.len != self.count()) {
            return error.PexInvalidFlags;
        }
        const bytes = self.bytes[index * self.stride() ..][0..self.stride()];
        return .{
            .address = try compact(bytes),
            .flags = if (self.flags.len == 0) 0 else self.flags[index],
        };
    }

    fn stride(self: Contacts) usize {
        return if (self.ipv6) 18 else 6;
    }
};

pub const Message = struct {
    added: [2]Contacts = .{ .{}, .{ .ipv6 = true } },
    dropped: [2]Contacts = .{ .{}, .{ .ipv6 = true } },

    pub fn added_count(self: Message) usize {
        return self.added[0].count() + self.added[1].count();
    }

    pub fn dropped_count(self: Message) usize {
        return self.dropped[0].count() + self.dropped[1].count();
    }
};

pub const EncodeOptions = struct {
    added: []const Peer = &.{},
    dropped: []const Peer = &.{},
};

pub fn encode(options: EncodeOptions, output: []u8) Error![]const u8 {
    try validate_encoding(options);
    var writer: Io.Writer = .fixed(output[0..@min(output.len, payload_bytes_max)]);
    encode_fields(options, &writer) catch return error.BufferTooSmall;
    return writer.buffered();
}

fn validate_encoding(options: EncodeOptions) Error!void {
    if (options.added.len > peers_max or options.dropped.len > peers_max) {
        return error.TooManyPexPeers;
    }
    try validate_peers(options.added);
    try validate_peers(options.dropped);
    for (options.added) |added| {
        for (options.dropped) |dropped| {
            if (added.address.eql(&dropped.address)) return error.PexConflictingPeer;
        }
    }
}

fn validate_peers(peers: []const Peer) Error!void {
    for (peers, 0..) |peer, index| {
        try validate_address(peer.address);
        for (peers[0..index]) |previous| {
            if (peer.address.eql(&previous.address)) return error.PexDuplicatePeer;
        }
    }
}

fn encode_fields(options: EncodeOptions, writer: *Io.Writer) Io.Writer.Error!void {
    try writer.writeByte('d');
    if (options.added.len == 0 and options.dropped.len == 0) {
        try writer.writeAll("5:added0:");
    }
    for ([_]bool{ false, true }) |ipv6| {
        if (family_count(options.added, ipv6) == 0) continue;
        try write_contacts(writer, if (ipv6) "added6" else "added", options.added, ipv6);
        try write_flags(writer, if (ipv6) "added6.f" else "added.f", options.added, ipv6);
    }
    for ([_]bool{ false, true }) |ipv6| {
        if (family_count(options.dropped, ipv6) == 0) continue;
        try write_contacts(writer, if (ipv6) "dropped6" else "dropped", options.dropped, ipv6);
    }
    try writer.writeByte('e');
}

fn family_count(peers: []const Peer, ipv6: bool) usize {
    var count: usize = 0;
    for (peers) |peer| {
        if ((peer.address == .ip6) == ipv6) count += 1;
    }
    return count;
}

fn write_contacts(
    writer: *Io.Writer,
    key: []const u8,
    peers: []const Peer,
    ipv6: bool,
) Io.Writer.Error!void {
    const stride: usize = if (ipv6) 18 else 6;
    try writer.print("{d}:{s}{d}:", .{ key.len, key, family_count(peers, ipv6) * stride });
    for (peers) |peer| {
        if ((peer.address == .ip6) != ipv6) continue;
        switch (peer.address) {
            .ip4 => |address| try writer.writeAll(&address.bytes),
            .ip6 => |address| try writer.writeAll(&address.bytes),
        }
        var port: [2]u8 = undefined;
        std.mem.writeInt(u16, &port, peer.address.getPort(), .big);
        try writer.writeAll(&port);
    }
}

fn write_flags(
    writer: *Io.Writer,
    key: []const u8,
    peers: []const Peer,
    ipv6: bool,
) Io.Writer.Error!void {
    try writer.print("{d}:{s}{d}:", .{ key.len, key, family_count(peers, ipv6) });
    for (peers) |peer| {
        if ((peer.address == .ip6) == ipv6) try writer.writeByte(peer.flags);
    }
}

pub fn decode(source: []const u8, nodes: []bencode.Node, options: Options) Error!Message {
    if (source.len > payload_bytes_max) return error.PexMessageTooLarge;
    const tree = try bencode.parse_with_buffer(source, nodes, bencode.peer_message_options);
    const root = tree.root() orelse return error.PexInvalidMessage;
    if (root.data != .dict) return error.PexInvalidMessage;
    var message: Message = .{};
    var fields: usize = 0;
    for ([_][]const u8{ "added", "added6" }, 0..) |key, family| {
        if (try field(tree, key)) |bytes| {
            message.added[family].bytes = bytes;
            fields += 1;
        }
    }
    for ([_][]const u8{ "dropped", "dropped6" }, 0..) |key, family| {
        if (try field(tree, key)) |bytes| {
            message.dropped[family].bytes = bytes;
            fields += 1;
        }
    }
    if (fields == 0) return error.PexInvalidMessage;
    for ([_][]const u8{ "added.f", "added6.f" }, 0..) |key, family| {
        if (try field(tree, key)) |bytes| {
            const contacts = &message.added[family];
            if (bytes.len != contacts.count()) return error.PexInvalidFlags;
            contacts.flags = bytes;
        }
    }
    try validate(message, options);
    return message;
}

fn field(tree: bencode.Tree, key: []const u8) Error!?[]const u8 {
    const index = tree.get(tree.root_index, key) orelse return null;
    const node = tree.get_node(index) orelse return error.PexInvalidField;
    if (node.data != .string) return error.PexInvalidField;
    return tree.bytes(node.data.string) orelse return error.PexInvalidField;
}

fn validate(message: Message, options: Options) Error!void {
    for (message.added) |contacts| try validate_contacts(contacts);
    for (message.dropped) |contacts| try validate_contacts(contacts);
    const limit: usize = if (options.initial) peers_max else changes_max;
    if (message.added_count() > limit or message.dropped_count() > limit) {
        return error.TooManyPexPeers;
    }
    for (message.added, message.dropped) |added, dropped| {
        for (0..added.count()) |index| {
            const address = (try added.get(index)).address;
            for (0..dropped.count()) |other| {
                const candidate = (try dropped.get(other)).address;
                if (address.eql(&candidate)) return error.PexConflictingPeer;
            }
        }
    }
}

fn validate_contacts(contacts: Contacts) Error!void {
    if (contacts.bytes.len % contacts.stride() != 0) return error.PexInvalidContacts;
    if (contacts.count() > peers_max) return error.TooManyPexPeers;
    for (0..contacts.count()) |index| {
        const address = (try contacts.get(index)).address;
        for (0..index) |previous| {
            const candidate = (try contacts.get(previous)).address;
            if (address.eql(&candidate)) return error.PexDuplicatePeer;
        }
    }
}

pub fn compact(bytes: []const u8) Error!Io.net.IpAddress {
    const address: Io.net.IpAddress = switch (bytes.len) {
        6 => .{ .ip4 = .{
            .bytes = bytes[0..4].*,
            .port = std.mem.readInt(u16, bytes[4..6], .big),
        } },
        18 => .{ .ip6 = .{
            .bytes = bytes[0..16].*,
            .port = std.mem.readInt(u16, bytes[16..18], .big),
        } },
        else => return error.PexInvalidContacts,
    };
    try validate_address(address);
    return address;
}

pub fn validate_address(address: Io.net.IpAddress) Error!void {
    if (address.getPort() == 0) return error.PexInvalidAddress;
    switch (address) {
        .ip4 => |value| {
            if (value.bytes[0] == 0 or value.bytes[0] >= 224) return error.PexInvalidAddress;
        },
        .ip6 => |value| {
            if (std.mem.allEqual(u8, &value.bytes, 0) or value.bytes[0] == 255 or
                value.interface.index != 0) return error.PexInvalidAddress;
            if (std.mem.allEqual(u8, value.bytes[0..10], 0) and
                value.bytes[10] == 255 and value.bytes[11] == 255)
            {
                return error.PexInvalidAddress;
            }
        },
    }
}

test "PEX codec: borrowed dual-family contacts preserve flags and drops" {
    const source = "d5:added6:\x7f\x00\x00\x01\x1a\xe1" ++
        "7:added.f1:\xff6:added618:" ++
        "\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x01\x1a\xe2" ++
        "8:added6.f1:\x047:dropped6:\x7f\x00\x00\x02\x1a\xe3e";
    var nodes: [32]bencode.Node = undefined;
    const message = try decode(source, &nodes, .{});
    try std.testing.expectEqual(@as(usize, 2), message.added_count());
    try std.testing.expectEqual(@as(usize, 1), message.dropped_count());
    try std.testing.expectEqual(@as(u16, 6881), (try message.added[0].get(0)).address.getPort());
    try std.testing.expectEqual(@as(u16, 6882), (try message.added[1].get(0)).address.getPort());
    try std.testing.expectEqual(@as(u8, 255), (try message.added[0].get(0)).flags);
    try std.testing.expectEqual(@as(u8, 4), (try message.added[1].get(0)).flags);
    const begin = @intFromPtr(source.ptr);
    const end = begin + source.len;
    for (message.added) |contacts| {
        try std.testing.expect(@intFromPtr(contacts.bytes.ptr) >= begin);
        try std.testing.expect(@intFromPtr(contacts.bytes.ptr) + contacts.bytes.len <= end);
    }
    try std.testing.expectError(error.PexInvalidIndex, message.added[0].get(1));
    try std.testing.expectError(error.PexInvalidIndex, message.dropped[1].get(0));
}

test "PEX codec: malformed dictionaries lists flags and conflicts reject" {
    const cases = [_]struct { source: []const u8, failure: anyerror }{
        .{ .source = "le", .failure = error.PexInvalidMessage },
        .{ .source = "de", .failure = error.PexInvalidMessage },
        .{ .source = "d5:addedlee", .failure = error.PexInvalidField },
        .{ .source = "d5:added1:xe", .failure = error.PexInvalidContacts },
        .{ .source = "d5:added0:7:added.f1:xe", .failure = error.PexInvalidFlags },
        .{
            .source = "d5:added6:\x7f\x00\x00\x01\x1a\xe17:added.f0:e",
            .failure = error.PexInvalidFlags,
        },
        .{
            .source = "d5:added12:\x7f\x00\x00\x01\x1a\xe1" ++
                "\x7f\x00\x00\x01\x1a\xe1e",
            .failure = error.PexDuplicatePeer,
        },
        .{ .source = "d5:added6:\x7f\x00\x00\x01\x1a\xe1" ++
            "7:dropped6:\x7f\x00\x00\x01\x1a\xe1e", .failure = error.PexConflictingPeer },
    };
    var nodes: [32]bencode.Node = undefined;
    for (cases) |case| {
        try std.testing.expectError(case.failure, decode(case.source, &nodes, .{}));
    }
    const empty = try decode("d5:added0:1:xi9ee", &nodes, .{});
    try std.testing.expectEqual(@as(usize, 0), empty.added_count());
}

test "PEX codec: unsorted keys are accepted and duplicate keys reject" {
    var nodes: [32]bencode.Node = undefined;
    const unsorted = "d7:dropped0:5:added6:\x7f\x00\x00\x01\x1a\xe1e";
    const message = try decode(unsorted, &nodes, .{});
    try std.testing.expectEqual(@as(usize, 1), message.added_count());
    try std.testing.expectError(
        error.DuplicateKey,
        decode("d5:added0:7:dropped0:5:added0:e", &nodes, .{}),
    );
}

test "PEX codec: truncation fixed parser storage and packet capacity reject" {
    const source = "d5:added6:\x7f\x00\x00\x01\x1a\xe1e";
    var nodes: [32]bencode.Node = undefined;
    for (0..source.len) |length| {
        if (decode(source[0..length], &nodes, .{})) |_| {
            return error.TestUnexpectedResult;
        } else |_| {}
    }
    try std.testing.expectError(error.BufferTooSmall, decode(source, nodes[0..2], .{}));
    var oversized: [payload_bytes_max + 1]u8 = undefined;
    try std.testing.expectError(error.PexMessageTooLarge, decode(&oversized, &nodes, .{}));
}

test "PEX codec: unsafe addresses reject while loopback remains admitted" {
    const bad_v4 = [_][6]u8{
        .{ 0, 0, 0, 1, 1, 1 },         .{ 224, 0, 0, 1, 1, 1 },
        .{ 255, 255, 255, 255, 1, 1 }, .{ 127, 0, 0, 1, 0, 0 },
    };
    for (bad_v4) |bytes| try std.testing.expectError(error.PexInvalidAddress, compact(&bytes));
    var bytes: [18]u8 = @splat(0);
    bytes[17] = 1;
    try std.testing.expectError(error.PexInvalidAddress, compact(&bytes));
    bytes[0] = 255;
    try std.testing.expectError(error.PexInvalidAddress, compact(&bytes));
    bytes[0] = 0;
    bytes[10] = 255;
    bytes[11] = 255;
    bytes[12] = 127;
    bytes[15] = 1;
    try std.testing.expectError(error.PexInvalidAddress, compact(&bytes));
    bytes[10] = 0;
    bytes[11] = 0;
    bytes[12] = 0;
    const address = try compact(&bytes);
    try std.testing.expectEqual(@as(u16, 1), address.getPort());
}

fn make_contacts(count: usize, ipv6: bool, output: []u8) ![]const u8 {
    var writer: Io.Writer = .fixed(output);
    const stride: usize = if (ipv6) 18 else 6;
    try writer.print("d{d}:{s}{d}:", .{
        @as(usize, if (ipv6) 6 else 5), if (ipv6) "added6" else "added", count * stride,
    });
    for (0..count) |index| {
        var bytes: [18]u8 = @splat(0);
        if (ipv6) {
            bytes[0] = 32;
            bytes[1] = 1;
            bytes[15] = @intCast(index);
            bytes[17] = 1;
        } else {
            bytes[0] = 127;
            bytes[3] = @intCast(index);
            bytes[5] = 1;
        }
        try writer.writeAll(bytes[0..stride]);
    }
    try writer.writeByte('e');
    return output[0..writer.end];
}

test "PEX codec: initial and subsequent limits apply across both families" {
    var output: [2048]u8 = undefined;
    var nodes: [32]bencode.Node = undefined;
    for ([_]bool{ false, true }) |ipv6| {
        const source = try make_contacts(peers_max, ipv6, &output);
        const initial = try decode(source, &nodes, .{});
        try std.testing.expectEqual(@as(usize, peers_max), initial.added_count());
        try std.testing.expectError(error.TooManyPexPeers, decode(source, &nodes, .{
            .initial = false,
        }));
        const next = try make_contacts(changes_max, ipv6, &output);
        _ = try decode(next, &nodes, .{ .initial = false });
        const too_many = try make_contacts(peers_max + 1, ipv6, &output);
        try std.testing.expectError(error.TooManyPexPeers, decode(too_many, &nodes, .{}));
    }
}

test "PEX codec: combined families and drops share the admission limits" {
    var v4_buffer: [512]u8 = undefined;
    var v6_buffer: [1536]u8 = undefined;
    var output: [2048]u8 = undefined;
    var nodes: [32]bencode.Node = undefined;
    for ([_]usize{ 25, 26, 33 }) |count| {
        const v4 = try make_contacts(count, false, &v4_buffer);
        const v6 = try make_contacts(count, true, &v6_buffer);
        var writer: Io.Writer = .fixed(&output);
        try writer.writeByte('d');
        try writer.writeAll(v4[1 .. v4.len - 1]);
        try writer.writeAll(v6[1 .. v6.len - 1]);
        try writer.writeByte('e');
        const source = output[0..writer.end];
        if (count == 33) {
            try std.testing.expectError(error.TooManyPexPeers, decode(source, &nodes, .{}));
        } else {
            const message = try decode(source, &nodes, .{});
            try std.testing.expectEqual(2 * count, message.added_count());
            if (count == 25) {
                _ = try decode(source, &nodes, .{ .initial = false });
            } else try std.testing.expectError(error.TooManyPexPeers, decode(source, &nodes, .{
                .initial = false,
            }));
        }
    }
    const contacts = try make_contacts(peers_max, false, &v4_buffer);
    var writer: Io.Writer = .fixed(&output);
    try writer.writeAll("d7:dropped");
    try writer.writeAll(contacts[8..]);
    const message = try decode(output[0..writer.end], &nodes, .{});
    try std.testing.expectEqual(@as(usize, peers_max), message.dropped_count());
    try std.testing.expectError(error.TooManyPexPeers, decode(output[0..writer.end], &nodes, .{
        .initial = false,
    }));
}

test "PEX codec: fuzz hostile payloads retains borrowed validated contacts" {
    try std.testing.fuzz({}, fuzz_decode, .{});
}

fn fuzz_decode(_: void, smith: *std.testing.Smith) !void {
    var bytes: [2048]u8 = undefined;
    var source = bytes[0..smith.index(bytes.len + 1)];
    for (source) |*byte| byte.* = smith.value(u8);
    const initial = smith.value(bool);
    if (smith.value(bool)) {
        const count = smith.index(peers_max + 3);
        source = @constCast(try make_contacts(count, smith.value(bool), &bytes));
    }
    var nodes: [64]bencode.Node = undefined;
    const message = decode(source, &nodes, .{ .initial = initial }) catch return;
    const limit: usize = if (initial) peers_max else changes_max;
    try std.testing.expect(message.added_count() <= limit);
    try std.testing.expect(message.dropped_count() <= limit);
    const begin = @intFromPtr(source.ptr);
    for (message.added) |contacts| {
        if (contacts.bytes.len != 0) {
            try std.testing.expect(@intFromPtr(contacts.bytes.ptr) >= begin);
            try std.testing.expect(@intFromPtr(contacts.bytes.ptr) + contacts.bytes.len <=
                begin + source.len);
        }
        for (0..contacts.count()) |index| try validate_address((try contacts.get(index)).address);
    }
    for (message.dropped) |contacts| {
        for (0..contacts.count()) |index| try validate_address((try contacts.get(index)).address);
    }
}

test "PEX encode: canonical mixed families preserve opaque flags and exact contacts" {
    const added = [_]Peer{
        .{ .address = .{ .ip4 = .loopback(6881) }, .flags = 255 },
        .{ .address = try Io.net.IpAddress.parseLiteral("[::1]:6882"), .flags = 4 },
    };
    const dropped = [_]Peer{
        .{ .address = try Io.net.IpAddress.parseLiteral("127.0.0.2:6883"), .flags = 128 },
        .{ .address = try Io.net.IpAddress.parseLiteral("[::2]:6884"), .flags = 64 },
    };
    const expected = "d5:added6:\x7f\x00\x00\x01\x1a\xe1" ++
        "7:added.f1:\xff6:added618:" ++
        "\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x01\x1a\xe2" ++
        "8:added6.f1:\x047:dropped6:\x7f\x00\x00\x02\x1a\xe3" ++
        "8:dropped618:" ++
        "\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x1a\xe4e";
    var bytes: [256]u8 = undefined;
    const encoded = try encode(.{ .added = &added, .dropped = &dropped }, &bytes);
    try std.testing.expectEqualStrings(expected, encoded);
    var nodes: [32]bencode.Node = undefined;
    const decoded = try decode(encoded, &nodes, .{});
    try expect_encoded_peers(&added, decoded.added, true);
    try expect_encoded_peers(&dropped, decoded.dropped, false);
    for (0..encoded.len) |length| {
        var prefix: [256]u8 = undefined;
        try std.testing.expectError(error.BufferTooSmall, encode(.{
            .added = &added,
            .dropped = &dropped,
        }, prefix[0..length]));
    }
}

test "PEX encode: empty single family and dropped only payloads remain valid" {
    var bytes: [128]u8 = undefined;
    try std.testing.expectEqualStrings("d5:added0:e", try encode(.{}, &bytes));
    const peer = Peer{ .address = .{ .ip4 = .loopback(1) }, .flags = 0 };
    try std.testing.expectEqualStrings(
        "d5:added6:\x7f\x00\x00\x01\x00\x017:added.f1:\x00e",
        try encode(.{ .added = &.{peer} }, &bytes),
    );
    try std.testing.expectEqualStrings(
        "d7:dropped6:\x7f\x00\x00\x01\x00\x01e",
        try encode(.{ .dropped = &.{peer} }, &bytes),
    );
    const ipv6_peer = Peer{
        .address = try Io.net.IpAddress.parseLiteral("[::1]:1"),
        .flags = 16,
    };
    try std.testing.expectEqualStrings(
        "d6:added618:" ++
            "\x00\x00\x00\x00\x00\x00\x00\x00" ++
            "\x00\x00\x00\x00\x00\x00\x00\x01\x00\x01" ++
            "8:added6.f1:\x10e",
        try encode(.{ .added = &.{ipv6_peer} }, &bytes),
    );
    var nodes: [16]bencode.Node = undefined;
    const dropped = try decode(try encode(.{ .dropped = &.{peer} }, &bytes), &nodes, .{});
    try std.testing.expectEqual(@as(usize, 0), dropped.added_count());
    try std.testing.expectEqual(@as(usize, 1), dropped.dropped_count());
}

test "PEX encode: invalid peers duplicates conflicts and capacity reject before writing" {
    var bytes: [payload_bytes_max]u8 = @splat(0xaa);
    const peer = Peer{ .address = .{ .ip4 = .loopback(1) }, .flags = 255 };
    const bad_peer = Peer{ .address = .{ .ip4 = .loopback(0) }, .flags = 0 };
    try std.testing.expectError(
        error.PexInvalidAddress,
        encode(.{ .added = &.{bad_peer} }, &bytes),
    );
    try std.testing.expectError(error.PexDuplicatePeer, encode(.{
        .added = &.{ peer, peer },
    }, &bytes));
    try std.testing.expectError(error.PexDuplicatePeer, encode(.{
        .dropped = &.{ peer, peer },
    }, &bytes));
    try std.testing.expectError(error.PexConflictingPeer, encode(.{
        .added = &.{peer},
        .dropped = &.{peer},
    }, &bytes));
    var peers: [peers_max + 1]Peer = undefined;
    for (&peers, 0..) |*entry, index| {
        entry.* = .{ .address = .{ .ip4 = .loopback(@intCast(index + 1)) }, .flags = 16 };
    }
    try std.testing.expectError(error.TooManyPexPeers, encode(.{ .added = &peers }, &bytes));
    try std.testing.expectError(error.TooManyPexPeers, encode(.{ .dropped = &peers }, &bytes));
    for (bytes) |byte| try std.testing.expectEqual(@as(u8, 0xaa), byte);
    var nodes: [32]bencode.Node = undefined;
    const encoded = try encode(.{ .added = peers[0..peers_max] }, &bytes);
    const decoded = try decode(encoded, &nodes, .{});
    try std.testing.expectEqual(@as(usize, peers_max), decoded.added_count());
}

fn expect_encoded_peers(peers: []const Peer, contacts: [2]Contacts, flags: bool) !void {
    try std.testing.expectEqual(peers.len, contacts[0].count() + contacts[1].count());
    for ([_]bool{ false, true }, 0..) |ipv6, family| {
        var next: usize = 0;
        for (peers) |peer| {
            if ((peer.address == .ip6) != ipv6) continue;
            const decoded = try contacts[family].get(next);
            try std.testing.expect(peer.address.eql(&decoded.address));
            try std.testing.expectEqual(if (flags) peer.flags else 0, decoded.flags);
            next += 1;
        }
    }
}

test "PEX encode: fuzz bounded canonical serialization roundtrips borrowed contacts" {
    try std.testing.fuzz({}, fuzz_encode, .{});
}

fn fuzz_encode(_: void, smith: *std.testing.Smith) !void {
    var added: [peers_max]Peer = undefined;
    var dropped: [peers_max]Peer = undefined;
    for (&added, &dropped, 0..) |*add, *drop, index| {
        var address: Io.net.IpAddress = if (smith.value(bool))
            .{ .ip4 = .loopback(@intCast(index + 1)) }
        else
            try Io.net.IpAddress.parseLiteral("[::1]:1");
        address.setPort(@intCast(index + 1));
        add.* = .{ .address = address, .flags = smith.value(u8) };
        address.setPort(@intCast(index + peers_max + 1));
        drop.* = .{ .address = address, .flags = smith.value(u8) };
    }
    const additions = added[0..smith.index(added.len + 1)];
    const removals = dropped[0..smith.index(dropped.len + 1)];
    var bytes: [payload_bytes_max]u8 = undefined;
    const length = smith.index(bytes.len + 1);
    const source = encode(.{
        .added = additions,
        .dropped = removals,
    }, bytes[0..length]) catch |err| {
        try std.testing.expectEqual(error.BufferTooSmall, err);
        return;
    };
    try std.testing.expect(source.len <= payload_bytes_max);
    var nodes: [32]bencode.Node = undefined;
    const decoded = try decode(source, &nodes, .{});
    try expect_encoded_peers(additions, decoded.added, true);
    try expect_encoded_peers(removals, decoded.dropped, false);
}
