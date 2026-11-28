const std = @import("std");
const message = @import("message.zig");
const identity = @import("identity.zig");
const Sha256 = std.crypto.hash.sha2.Sha256;

pub const nodes_max = 1288;
pub const header_bytes = 64;
pub const bytes_max = header_bytes + nodes_max * 38;
pub const Init = struct { node_id: [20]u8, ipv6: bool };

pub const Encoder = struct {
    output: []u8,
    node_id: [20]u8,
    ipv6: bool,
    count: u16,
    finished: bool,

    pub fn init(output: []u8, options: Init) !Encoder {
        if (output.len < header_bytes) return error.DhtCacheCapacity;
        @memset(output[0..header_bytes], 0);
        @memcpy(output[0..4], "ZDR1");
        output[4] = if (options.ipv6) 6 else 4;
        @memcpy(output[8..28], &options.node_id);
        return .{
            .output = output,
            .node_id = options.node_id,
            .ipv6 = options.ipv6,
            .count = 0,
            .finished = false,
        };
    }

    pub fn append(self: *Encoder, contact: message.Contact) !void {
        try self.check();
        if (self.count == nodes_max) return error.DhtCacheCapacity;
        try validate_contact(contact, .{ .node_id = self.node_id, .ipv6 = self.ipv6 });
        const end = header_bytes + @as(usize, self.count) * stride(self.ipv6);
        if (self.output.len - end < stride(self.ipv6)) return error.DhtCacheCapacity;
        const decoded = Decoded{
            .source = self.output[0..end],
            .node_id = self.node_id,
            .ipv6 = self.ipv6,
            .count = self.count,
        };
        try decoded.check_duplicate(contact, self.count);
        const target = self.output[end..][0..stride(self.ipv6)];
        @memcpy(target[0..20], &contact.id);
        switch (contact.address) {
            .ip4 => |value| @memcpy(target[20..24], &value.bytes),
            .ip6 => |value| @memcpy(target[20..36], &value.bytes),
        }
        std.mem.writeInt(u16, target[target.len - 2 ..][0..2], contact.address.getPort(), .big);
        self.count += 1;
    }

    pub fn finish(self: *Encoder) ![]const u8 {
        try self.check();
        const end = header_bytes + @as(usize, self.count) * stride(self.ipv6);
        std.mem.writeInt(u16, self.output[6..8], self.count, .little);
        const digest = checksum(self.output[0..end]);
        @memcpy(self.output[32..64], &digest);
        self.finished = true;
        return self.output[0..end];
    }

    fn check(self: *const Encoder) !void {
        if (overlap(std.mem.asBytes(self), self.output)) return error.BufferOverlap;
        if (self.finished) return error.DhtCacheFinished;
        const end = header_bytes + @as(usize, self.count) * stride(self.ipv6);
        if (self.count > nodes_max or end > self.output.len) return error.DhtCacheInvalid;
    }
};

pub const Decoded = struct {
    source: []const u8,
    node_id: [20]u8,
    ipv6: bool,
    count: u16,

    pub fn contact_at(self: Decoded, index: u16) !message.Contact {
        if (index >= self.count or self.count > nodes_max) return error.DhtCacheInvalid;
        const start = header_bytes + @as(usize, index) * stride(self.ipv6);
        if (start > self.source.len or self.source.len - start < stride(self.ipv6))
            return error.DhtCacheInvalid;
        const record = self.source[start..][0..stride(self.ipv6)];
        return .{
            .id = record[0..20].*,
            .address = message.compact(record[20..]) catch return error.DhtCacheInvalid,
        };
    }

    fn check_duplicate(self: Decoded, contact: message.Contact, end: u16) !void {
        for (0..end) |index| {
            const previous = try self.contact_at(@intCast(index));
            if (std.mem.eql(u8, &previous.id, &contact.id) or
                previous.address.eql(&contact.address)) return error.DhtCacheDuplicate;
        }
    }
};

pub fn decode(source: []const u8) !Decoded {
    if (source.len < header_bytes or source.len > bytes_max) return error.DhtCacheInvalid;
    if (!std.mem.eql(u8, source[0..4], "ZDR1") or source[5] != 0 or
        !std.mem.allEqual(u8, source[28..32], 0)) return error.DhtCacheInvalid;
    const ipv6 = switch (source[4]) {
        4 => false,
        6 => true,
        else => return error.DhtCacheInvalid,
    };
    const count = std.mem.readInt(u16, source[6..8], .little);
    if (count > nodes_max or source.len != header_bytes + @as(usize, count) * stride(ipv6))
        return error.DhtCacheInvalid;
    const digest = checksum(source);
    if (!std.mem.eql(u8, source[32..64], &digest)) return error.DhtCacheInvalid;
    const decoded = Decoded{
        .source = source,
        .node_id = source[8..28].*,
        .ipv6 = ipv6,
        .count = count,
    };
    for (0..count) |index| {
        const contact = try decoded.contact_at(@intCast(index));
        try validate_contact(contact, .{ .node_id = decoded.node_id, .ipv6 = ipv6 });
        try decoded.check_duplicate(contact, @intCast(index));
    }
    return decoded;
}

fn validate_contact(contact: message.Contact, options: Init) !void {
    message.validate_address(contact.address) catch return error.DhtCacheInvalid;
    identity.validate(.{ .address = contact.address, .id = contact.id }) catch
        return error.DhtCacheInvalid;
    if ((contact.address == .ip6) != options.ipv6 or
        std.mem.eql(u8, &contact.id, &options.node_id)) return error.DhtCacheInvalid;
    if (contact.address == .ip6 and contact.address.ip6.flow != 0)
        return error.DhtCacheInvalid;
}

fn stride(ipv6: bool) usize {
    return if (ipv6) 38 else 26;
}

fn checksum(source: []const u8) [32]u8 {
    var hash = Sha256.init(.{});
    hash.update(source[0..32]);
    hash.update(source[64..]);
    return hash.finalResult();
}

fn overlap(first: []const u8, second: []const u8) bool {
    if (first.len == 0 or second.len == 0) return false;
    const first_start = @intFromPtr(first.ptr);
    const second_start = @intFromPtr(second.ptr);
    return if (first_start <= second_start)
        second_start - first_start < first.len
    else
        first_start - second_start < second.len;
}

fn test_contact(ipv6: bool, index: u16) message.Contact {
    const address: std.Io.net.IpAddress = if (ipv6)
        .{ .ip6 = .{
            .bytes = .{ 0xfc, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1 },
            .port = index + 1,
        } }
    else
        .{ .ip4 = .{ .bytes = .{ 127, 0, 0, 1 }, .port = index + 1 } };
    var random: [20]u8 = @splat(0xa5);
    std.mem.writeInt(u16, random[18..20], index, .big);
    return .{
        .id = identity.create(.{ .address = address, .random = random }),
        .address = address,
    };
}

fn test_rehash(source: []u8) void {
    const digest = checksum(source);
    @memcpy(source[32..64], &digest);
}

test "DHT routing cache: empty and full families round trip without allocation" {
    var output: [bytes_max]u8 = undefined;
    for ([_]bool{ false, true }) |ipv6| {
        var encoder = try Encoder.init(&output, .{ .node_id = @splat(0), .ipv6 = ipv6 });
        const empty = try encoder.finish();
        try std.testing.expectEqual(@as(usize, header_bytes), empty.len);
        try std.testing.expectEqual(@as(u16, 0), (try decode(empty)).count);
        encoder = try Encoder.init(&output, .{ .node_id = @splat(0), .ipv6 = ipv6 });
        for (0..nodes_max) |index| try encoder.append(test_contact(ipv6, @intCast(index)));
        try std.testing.expectError(
            error.DhtCacheCapacity,
            encoder.append(test_contact(ipv6, 2000)),
        );
        const encoded = try encoder.finish();
        const decoded = try decode(encoded);
        try std.testing.expectEqual(@as(u16, nodes_max), decoded.count);
        try std.testing.expectEqual(ipv6, decoded.ipv6);
        for (0..nodes_max) |index| {
            const actual = try decoded.contact_at(@intCast(index));
            const expected = test_contact(ipv6, @intCast(index));
            try std.testing.expectEqualSlices(u8, &expected.id, &actual.id);
            try std.testing.expect(expected.address.eql(&actual.address));
        }
        try std.testing.expectError(error.DhtCacheInvalid, decoded.contact_at(nodes_max));
        try std.testing.expectError(error.DhtCacheFinished, encoder.finish());
    }
}

test "DHT routing cache: all truncations corruption trailing and header fields rejected" {
    var output: [bytes_max + 1]u8 = undefined;
    var encoder = try Encoder.init(&output, .{ .node_id = @splat(0), .ipv6 = false });
    try encoder.append(test_contact(false, 0));
    const encoded = try encoder.finish();
    for (0..encoded.len) |end| {
        try std.testing.expectError(error.DhtCacheInvalid, decode(output[0..end]));
    }
    for (0..encoded.len) |index| {
        output[index] ^= 1;
        try std.testing.expectError(error.DhtCacheInvalid, decode(encoded));
        output[index] ^= 1;
    }
    output[encoded.len] = 0;
    try std.testing.expectError(error.DhtCacheInvalid, decode(output[0 .. encoded.len + 1]));
    for ([_]usize{ 0, 4, 5, 28, 31 }) |index| {
        output[index] = 0xff;
        test_rehash(output[0..encoded.len]);
        try std.testing.expectError(error.DhtCacheInvalid, decode(encoded));
        encoder = try Encoder.init(&output, .{ .node_id = @splat(0), .ipv6 = false });
        try encoder.append(test_contact(false, 0));
        _ = try encoder.finish();
    }
    std.mem.writeInt(u16, output[6..8], nodes_max + 1, .little);
    test_rehash(output[0..encoded.len]);
    try std.testing.expectError(error.DhtCacheInvalid, decode(encoded));
}

test "DHT routing cache: duplicate identities and endpoints rejected before mutation" {
    var output: [bytes_max]u8 = undefined;
    var encoder = try Encoder.init(&output, .{ .node_id = @splat(0), .ipv6 = false });
    const first = test_contact(false, 1);
    try encoder.append(first);
    var duplicate = test_contact(false, 2);
    duplicate.id = first.id;
    try std.testing.expectError(error.DhtCacheDuplicate, encoder.append(duplicate));
    duplicate = test_contact(false, 2);
    duplicate.address = first.address;
    try std.testing.expectError(error.DhtCacheDuplicate, encoder.append(duplicate));
    try std.testing.expectEqual(@as(u16, 1), encoder.count);
    try encoder.append(test_contact(false, 2));
    const encoded = try encoder.finish();
    @memcpy(output[90..116], output[64..90]);
    test_rehash(output[0..encoded.len]);
    try std.testing.expectError(error.DhtCacheDuplicate, decode(encoded));
}

test "DHT routing cache: invalid contacts capacities and borrowed bounds" {
    var output: [bytes_max]u8 = undefined;
    try std.testing.expectError(
        error.DhtCacheCapacity,
        Encoder.init(output[0..63], .{ .node_id = @splat(0), .ipv6 = false }),
    );
    var encoder = try Encoder.init(output[0..64], .{ .node_id = @splat(0), .ipv6 = false });
    try std.testing.expectError(error.DhtCacheCapacity, encoder.append(test_contact(false, 0)));
    encoder = try Encoder.init(&output, .{ .node_id = @splat(0), .ipv6 = false });
    var contact = test_contact(false, 0);
    contact.id = @splat(0);
    try std.testing.expectError(error.DhtCacheInvalid, encoder.append(contact));
    contact = test_contact(false, 0);
    contact.address.ip4.port = 0;
    try std.testing.expectError(error.DhtCacheInvalid, encoder.append(contact));
    contact = test_contact(false, 0);
    contact.address.ip4.bytes[0] = 224;
    try std.testing.expectError(error.DhtCacheInvalid, encoder.append(contact));
    try std.testing.expectError(error.DhtCacheInvalid, encoder.append(test_contact(true, 0)));
    const public = try std.Io.net.IpAddress.parseLiteral("8.8.8.8:9999");
    contact = .{
        .id = identity.create(.{ .address = public, .random = @splat(1) }),
        .address = public,
    };
    contact.id[0] ^= 1;
    try std.testing.expectError(error.DhtCacheInvalid, encoder.append(contact));
    try encoder.append(test_contact(false, 1));
    var decoded = try decode(try encoder.finish());
    decoded.source = decoded.source[0..65];
    try std.testing.expectError(error.DhtCacheInvalid, decoded.contact_at(0));
    decoded.count = nodes_max + 1;
    try std.testing.expectError(error.DhtCacheInvalid, decoded.contact_at(0));
}

test "DHT routing cache: encoder overlap is rejected without corrupting result" {
    var storage: [bytes_max]u8 align(@alignOf(Encoder)) = undefined;
    const pointer: *Encoder = @ptrCast(storage[0..@sizeOf(Encoder)]);
    pointer.* = try Encoder.init(&storage, .{ .node_id = @splat(0), .ipv6 = false });
    try std.testing.expectError(error.BufferOverlap, pointer.append(test_contact(false, 0)));
    try std.testing.expectError(error.BufferOverlap, pointer.finish());
}

test "DHT routing cache: checksum does not bypass contact validation" {
    var output: [bytes_max + 1]u8 = undefined;
    for (0..4) |mode| {
        var encoder = try Encoder.init(&output, .{ .node_id = @splat(0), .ipv6 = false });
        try encoder.append(test_contact(false, 1));
        const encoded = try encoder.finish();
        switch (mode) {
            0 => @memcpy(output[64..84], output[8..28]),
            1 => @memset(output[88..90], 0),
            2 => output[84] = 224,
            3 => {
                output[84..88].* = .{ 8, 8, 8, 8 };
                const public = try message.compact(output[84..90]);
                var id = identity.create(.{ .address = public, .random = @splat(1) });
                id[0] ^= 1;
                @memcpy(output[64..84], &id);
            },
            else => return error.UnexpectedTestMode,
        }
        test_rehash(output[0..encoded.len]);
        try std.testing.expectError(error.DhtCacheInvalid, decode(encoded));
    }
    try std.testing.expectError(error.DhtCacheInvalid, decode(&output));
}

test "DHT routing cache: bounded mutation fuzzing" {
    try std.testing.fuzz({}, fuzz_cache, .{});
}

fn fuzz_cache(_: void, smith: *std.testing.Smith) !void {
    var source: [1024]u8 = undefined;
    var length: usize = 0;
    if (smith.value(bool)) {
        const ipv6 = smith.value(bool);
        var encoder = try Encoder.init(&source, .{ .node_id = @splat(0), .ipv6 = ipv6 });
        for (0..smith.index(16)) |index| try encoder.append(test_contact(ipv6, @intCast(index)));
        const encoded = try encoder.finish();
        length = if (smith.value(bool)) encoded.len else smith.index(encoded.len + 1);
        if (length != 0 and smith.value(bool)) source[smith.index(length)] = smith.value(u8);
        if (length >= header_bytes and smith.value(bool)) test_rehash(source[0..length]);
    } else {
        length = smith.index(source.len + 1);
        for (source[0..length]) |*byte| byte.* = smith.value(u8);
    }
    const decoded = decode(source[0..length]) catch return;
    try std.testing.expectEqual(
        length,
        header_bytes + @as(usize, decoded.count) * stride(decoded.ipv6),
    );
    for (0..decoded.count) |index| {
        const contact = try decoded.contact_at(@intCast(index));
        try validate_contact(contact, .{ .node_id = decoded.node_id, .ipv6 = decoded.ipv6 });
    }
}
