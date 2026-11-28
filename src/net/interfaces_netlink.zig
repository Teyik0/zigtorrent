const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const posix = std.posix;

pub const bytes_max = 65536;
pub const links_max = 128;
pub const addresses_max = 64;
pub const receives_max = 256;
pub const Address = struct { index: u32, address: Io.net.IpAddress, prefix_bits: u8 };

const header_bytes = 16;
const link_body_bytes = 16;
const address_body_bytes = 8;
const message_done = 3;
const message_error = 2;
const message_new_link = 16;
const message_get_link = 18;
const message_new_address = 20;
const message_get_address = 22;
const request_flags = 0x1 | 0x300;
const family_netlink = 16;
const family_ip4 = 2;
const family_ip6 = 10;
const attribute_address = 1;
const attribute_local = 2;
const flag_up = 0x1;
const flag_loopback = 0x8;
const flag_point_to_point = 0x10;
const flag_multicast = 0x1000;
const address_flags_unusable = 0x08 | 0x40;
const endian = builtin.cpu.arch.endian();

const Link = struct { index: u32, flags: u32 };

pub const Links = struct {
    items: [links_max]Link = undefined,
    len: usize = 0,

    fn add(self: *Links, index: u32, flags: u32) !void {
        if (index == 0) return error.InvalidNetlinkMessage;
        for (self.items[0..self.len]) |item|
            if (item.index == index) return error.InvalidNetlinkMessage;
        if (self.len == links_max) return error.TooManyInterfaces;
        self.items[self.len] = .{ .index = index, .flags = flags };
        self.len += 1;
    }

    pub fn eligible(self: *const Links, index: u32) bool {
        for (self.items[0..self.len]) |item| {
            if (item.index != index) continue;
            const required = flag_up | flag_multicast;
            return item.flags & required == required and
                item.flags & (flag_loopback | flag_point_to_point) == 0;
        }
        return false;
    }
};

const Message = struct { kind: u16, sequence: u32, body: []const u8 };

const Cursor = struct {
    bytes: []const u8,
    offset: usize = 0,

    fn next(self: *Cursor) !?Message {
        if (self.offset == self.bytes.len) return null;
        const remaining = self.bytes[self.offset..];
        if (remaining.len < header_bytes) return error.InvalidNetlinkMessage;
        const length = read_u32(remaining, 0);
        if (length < header_bytes or length > remaining.len) return error.InvalidNetlinkMessage;
        self.offset += @min(remaining.len, std.mem.alignForward(usize, length, 4));
        return .{
            .kind = read_u16(remaining, 4),
            .sequence = read_u32(remaining, 8),
            .body = remaining[header_bytes..length],
        };
    }
};

pub fn parse_links(bytes: []const u8, links: *Links) !void {
    if (bytes.len > bytes_max) return error.NetlinkDumpTooLarge;
    var cursor: Cursor = .{ .bytes = bytes };
    while (try cursor.next()) |message| {
        if (message.kind == message_error) return error.NetlinkRequestRejected;
        if (message.kind != message_new_link) continue;
        if (message.body.len < link_body_bytes) return error.InvalidNetlinkMessage;
        const index = std.mem.readInt(i32, message.body[4..8], endian);
        if (index <= 0) return error.InvalidNetlinkMessage;
        try links.add(@intCast(index), read_u32(message.body, 8));
    }
}

pub fn parse_addresses(bytes: []const u8, links: *const Links, output: []Address) ![]Address {
    if (bytes.len > bytes_max) return error.NetlinkDumpTooLarge;
    var cursor: Cursor = .{ .bytes = bytes };
    var count: usize = 0;
    while (try cursor.next()) |message| {
        if (message.kind == message_error) return error.NetlinkRequestRejected;
        if (message.kind != message_new_address) continue;
        const address = try decode_address(message.body) orelse continue;
        if (!links.eligible(address.index)) continue;
        if (count == output.len) return error.TooManyInterfaces;
        output[count] = address;
        count += 1;
    }
    return output[0..count];
}

fn decode_address(body: []const u8) !?Address {
    if (body.len < address_body_bytes) return error.InvalidNetlinkMessage;
    const family = body[0];
    const prefix_bits = body[1];
    const index = read_u32(body, 4);
    if (family != family_ip4 and family != family_ip6) return null;
    if (body[2] & address_flags_unusable != 0) return null;
    const length: usize = if (family == family_ip4) 4 else 16;
    if (prefix_bits > length * 8) return error.InvalidNetlinkMessage;
    var local: ?[]const u8 = null;
    var remote: ?[]const u8 = null;
    var offset: usize = address_body_bytes;
    while (offset < body.len) {
        if (body.len - offset < 4) return error.InvalidNetlinkMessage;
        const attribute_len = read_u16(body, offset);
        if (attribute_len < 4 or attribute_len > body.len - offset)
            return error.InvalidNetlinkMessage;
        const data = body[offset + 4 .. offset + attribute_len];
        const kind = read_u16(body, offset + 2);
        if (kind == attribute_local or kind == attribute_address) {
            if (data.len != length) return error.InvalidNetlinkMessage;
            if (kind == attribute_local) local = data else remote = data;
        }
        offset += @min(body.len - offset, std.mem.alignForward(usize, attribute_len, 4));
    }
    const chosen = (if (family == family_ip4) local orelse remote else remote orelse local) orelse
        return null;
    const address: Io.net.IpAddress = if (family == family_ip4)
        .{ .ip4 = .{ .bytes = chosen[0..4].*, .port = 0 } }
    else
        .{ .ip6 = .{ .bytes = chosen[0..16].*, .port = 0, .interface = .{ .index = index } } };
    return .{ .index = index, .address = address, .prefix_bits = prefix_bits };
}

pub fn discover(io: Io, buffer: []u8, output: []Address) ![]Address {
    if (builtin.os.tag != .linux) return error.InterfaceEnumerationUnsupported;
    if (buffer.len < bytes_max) return error.BufferTooSmall;
    try io.checkCancel();
    const flags = posix.SOCK.RAW | posix.SOCK.CLOEXEC;
    const rc = posix.system.socket(family_netlink, flags, 0);
    try netlink_success(posix.errno(rc));
    const fd: posix.fd_t = @intCast(rc);
    defer Io.Threaded.closeFd(fd);
    var links: Links = .{};
    try parse_links(try dump(fd, message_get_link, 1, buffer[0..bytes_max]), &links);
    try io.checkCancel();
    const bytes = try dump(fd, message_get_address, 2, buffer[0..bytes_max]);
    return parse_addresses(bytes, &links, output);
}

fn dump(fd: posix.fd_t, kind: u16, sequence: u32, buffer: []u8) ![]const u8 {
    var request: [header_bytes + link_body_bytes]u8 = @splat(0);
    const body_bytes: usize = if (kind == message_get_link) link_body_bytes else address_body_bytes;
    const length = header_bytes + body_bytes;
    std.mem.writeInt(u32, request[0..4], @intCast(length), endian);
    std.mem.writeInt(u16, request[4..6], kind, endian);
    std.mem.writeInt(u16, request[6..8], request_flags, endian);
    std.mem.writeInt(u32, request[8..12], sequence, endian);
    const sent = posix.system.sendto(fd, &request, length, 0, null, 0);
    try netlink_success(posix.errno(sent));
    var filled: usize = 0;
    for (0..receives_max) |_| {
        if (filled == buffer.len) return error.NetlinkDumpTooLarge;
        const space = buffer[filled..];
        const received = posix.system.recvfrom(fd, space.ptr, space.len, 0, null, null);
        try netlink_success(posix.errno(received));
        const count: usize = @intCast(received);
        if (count == 0) return error.InvalidNetlinkMessage;
        if (count == space.len) return error.NetlinkDumpTooLarge;
        const chunk = space[0..count];
        filled += count;
        if (try finished(chunk, sequence)) return buffer[0..filled];
    }
    return error.NetlinkDumpTooLarge;
}

fn finished(chunk: []const u8, sequence: u32) !bool {
    var cursor: Cursor = .{ .bytes = chunk };
    while (try cursor.next()) |message| {
        if (message.sequence != sequence) return error.InvalidNetlinkMessage;
        if (message.kind == message_error) return error.NetlinkRequestRejected;
        if (message.kind == message_done) return true;
    }
    return false;
}

fn netlink_success(status: posix.E) !void {
    return switch (status) {
        .SUCCESS => {},
        .ACCES, .PERM => error.AccessDenied,
        .AFNOSUPPORT, .PROTONOSUPPORT => error.InterfaceEnumerationUnsupported,
        .MFILE => error.ProcessFdQuotaExceeded,
        .NFILE => error.SystemFdQuotaExceeded,
        .NOBUFS, .NOMEM => error.SystemResources,
        .INTR => error.Interrupted,
        else => error.Unexpected,
    };
}

fn read_u16(bytes: []const u8, offset: usize) u16 {
    return std.mem.readInt(u16, bytes[offset..][0..2], endian);
}

fn read_u32(bytes: []const u8, offset: usize) u32 {
    return std.mem.readInt(u32, bytes[offset..][0..4], endian);
}

const TestWriter = struct {
    bytes: []u8,
    len: usize = 0,

    fn header(self: *TestWriter, kind: u16, body_len: usize) usize {
        const start = self.len;
        @memset(self.bytes[start..][0..header_bytes], 0);
        std.mem.writeInt(u32, self.bytes[start..][0..4], @intCast(header_bytes + body_len), endian);
        std.mem.writeInt(u16, self.bytes[start + 4 ..][0..2], kind, endian);
        self.len += header_bytes;
        return start;
    }

    fn link(self: *TestWriter, index: i32, flags: u32) void {
        _ = self.header(message_new_link, link_body_bytes);
        const body = self.bytes[self.len..][0..link_body_bytes];
        @memset(body, 0);
        std.mem.writeInt(i32, body[4..8], index, endian);
        std.mem.writeInt(u32, body[8..12], flags, endian);
        self.len += link_body_bytes;
    }

    fn address(self: *TestWriter, family: u8, prefix: u8, index: u32, bytes: []const u8) void {
        const attribute_len = 4 + bytes.len;
        const body_len = address_body_bytes + attribute_len;
        _ = self.header(message_new_address, body_len);
        const body = self.bytes[self.len..][0..body_len];
        @memset(body, 0);
        body[0] = family;
        body[1] = prefix;
        std.mem.writeInt(u32, body[4..8], index, endian);
        std.mem.writeInt(u16, body[8..10], @intCast(attribute_len), endian);
        const kind: u16 = if (family == family_ip4) attribute_local else attribute_address;
        std.mem.writeInt(u16, body[10..12], kind, endian);
        @memcpy(body[12..][0..bytes.len], bytes);
        self.len += body_len;
    }
};

test "netlink interfaces: link flags gate addresses and families decode with scope" {
    var bytes: [1024]u8 = undefined;
    var writer: TestWriter = .{ .bytes = &bytes };
    writer.link(1, flag_up | flag_loopback | flag_multicast);
    writer.link(2, flag_up | flag_multicast | 0x40);
    writer.link(3, flag_up | flag_point_to_point | flag_multicast);
    writer.link(4, flag_up);
    var links: Links = .{};
    try parse_links(writer.bytes[0..writer.len], &links);
    try std.testing.expectEqual(@as(usize, 4), links.len);
    writer.len = 0;
    writer.address(family_ip4, 8, 1, &.{ 127, 0, 0, 1 });
    writer.address(family_ip4, 24, 2, &.{ 192, 168, 7, 2 });
    writer.address(family_ip4, 24, 3, &.{ 10, 8, 0, 2 });
    writer.address(family_ip4, 24, 4, &.{ 10, 9, 0, 2 });
    const link_local = [_]u8{ 0xfe, 0x80, 0, 0, 0, 0, 0, 0, 1, 2, 3, 4, 5, 6, 7, 8 };
    writer.address(family_ip6, 64, 2, &link_local);
    var output: [8]Address = undefined;
    const found = try parse_addresses(writer.bytes[0..writer.len], &links, &output);
    try std.testing.expectEqual(@as(usize, 2), found.len);
    try std.testing.expectEqualSlices(u8, &.{ 192, 168, 7, 2 }, &found[0].address.ip4.bytes);
    try std.testing.expectEqual(@as(u8, 24), found[0].prefix_bits);
    try std.testing.expectEqual(@as(u32, 2), found[1].address.ip6.interface.index);
    try std.testing.expectEqual(@as(u8, 64), found[1].prefix_bits);
    try std.testing.expectError(
        error.TooManyInterfaces,
        parse_addresses(writer.bytes[0..writer.len], &links, output[0..1]),
    );
}

test "netlink interfaces: truncated and malformed dumps fail explicitly" {
    var bytes: [256]u8 = undefined;
    var writer: TestWriter = .{ .bytes = &bytes };
    writer.address(family_ip4, 24, 2, &.{ 192, 168, 7, 2 });
    var links: Links = .{};
    try links.add(2, flag_up | flag_multicast);
    var output: [4]Address = undefined;
    for (1..writer.len) |length| {
        if (parse_addresses(writer.bytes[0..length], &links, &output)) |_| {
            return error.TestUnexpectedResult;
        } else |err| try std.testing.expectEqual(error.InvalidNetlinkMessage, err);
    }
    std.mem.writeInt(u16, writer.bytes[header_bytes + 8 ..][0..2], 9, endian);
    try std.testing.expectError(
        error.InvalidNetlinkMessage,
        parse_addresses(writer.bytes[0..writer.len], &links, &output),
    );
    std.mem.writeInt(u16, writer.bytes[header_bytes + 8 ..][0..2], 8, endian);
    writer.bytes[header_bytes + 1] = 40;
    try std.testing.expectError(
        error.InvalidNetlinkMessage,
        parse_addresses(writer.bytes[0..writer.len], &links, &output),
    );
    writer.len = 0;
    writer.link(5, flag_up);
    writer.link(5, flag_up);
    try std.testing.expectError(
        error.InvalidNetlinkMessage,
        parse_links(writer.bytes[0..writer.len], &links),
    );
    writer.len = 0;
    _ = writer.header(message_error, 4);
    @memset(writer.bytes[writer.len..][0..4], 0);
    writer.len += 4;
    try std.testing.expectError(
        error.NetlinkRequestRejected,
        parse_links(writer.bytes[0..writer.len], &links),
    );
}

test "netlink interfaces: link table capacity is bounded" {
    var bytes: [(links_max + 1) * 32]u8 = undefined;
    var writer: TestWriter = .{ .bytes = &bytes };
    for (0..links_max + 1) |index| writer.link(@intCast(index + 1), flag_up);
    var links: Links = .{};
    try std.testing.expectError(
        error.TooManyInterfaces,
        parse_links(writer.bytes[0..writer.len], &links),
    );
}

test "netlink interfaces: dump completion requires matching sequence" {
    var bytes: [64]u8 = undefined;
    var writer: TestWriter = .{ .bytes = &bytes };
    const start = writer.header(message_done, 4);
    @memset(writer.bytes[writer.len..][0..4], 0);
    writer.len += 4;
    std.mem.writeInt(u32, writer.bytes[start + 8 ..][0..4], 7, endian);
    try std.testing.expect(try finished(writer.bytes[0..writer.len], 7));
    try std.testing.expectError(
        error.InvalidNetlinkMessage,
        finished(writer.bytes[0..writer.len], 8),
    );
}
