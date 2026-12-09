const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const builtin = @import("builtin");
const policy = @import("policy.zig");
const netlink = @import("../net/interfaces_netlink.zig");
const iphlpapi = @import("../net/iphlpapi.zig");
const Io = std.Io;

pub const bytes_max = 65536;
const links_max = 128;
const windows_addresses_max = 64;
const windows_status_up = 1;
const windows_type_ppp = 23;
const windows_type_loopback = 24;
const windows_type_tunnel = 131;
const windows_flag_no_multicast = 0x10;
const windows_dad_preferred = 4;
const Link = struct { index: u16, flags: u32 };
const Links = struct {
    items: [links_max]Link = undefined,
    len: usize = 0,

    fn add(self: *Links, message: []const u8) !void {
        if (message.len < 16) return error.InvalidLsdInterfaceSnapshot;
        const index = read_u16(message, 12);
        if (index == 0) return error.InvalidLsdInterfaceSnapshot;
        for (self.items[0..self.len]) |item|
            if (item.index == index) return error.InvalidLsdInterfaceSnapshot;
        if (self.len == links_max) return error.TooManyLsdInterfaces;
        self.items[self.len] = .{ .index = index, .flags = read_u32(message, 8) };
        self.len += 1;
    }

    fn eligible(self: *const Links, index: u16) bool {
        for (self.items[0..self.len]) |item| {
            if (item.index != index) continue;
            return item.flags & 0x8001 == 0x8001 and item.flags & 0x18 == 0;
        }
        return false;
    }
};

const Cursor = struct {
    bytes: []const u8,
    offset: usize = 0,

    fn next(self: *Cursor) !?[]const u8 {
        if (self.offset == self.bytes.len) return null;
        const remaining = self.bytes[self.offset..];
        if (remaining.len < 4) return error.InvalidLsdInterfaceSnapshot;
        const length = read_u16(remaining, 0);
        if (length < 4 or length > remaining.len or remaining[2] != 5)
            return error.InvalidLsdInterfaceSnapshot;
        self.offset += length;
        return remaining[0..length];
    }
};

const Addresses = struct {
    mask: []const u8 = &.{},
    address: []const u8 = &.{},

    fn decode(message: []const u8) !Addresses {
        if (message.len < 20) return error.InvalidLsdInterfaceSnapshot;
        const present = read_u32(message, 4);
        if (present & ~@as(u32, 255) != 0) return error.InvalidLsdInterfaceSnapshot;
        var offset: usize = 20;
        var result: Addresses = .{};
        for (0..8) |index| {
            if (present & (@as(u32, 1) << @intCast(index)) == 0) continue;
            if (offset == message.len) return error.InvalidLsdInterfaceSnapshot;
            const length = message[offset];
            const padded = std.mem.alignForward(usize, @max(length, 1), 4);
            if (padded > message.len - offset) return error.InvalidLsdInterfaceSnapshot;
            const address = message[offset..][0..length];
            if (index == 2) result.mask = address;
            if (index == 5) result.address = address;
            offset += padded;
        }
        if (offset != message.len) return error.InvalidLsdInterfaceSnapshot;
        return result;
    }

    fn network(self: Addresses, index: u16) !?policy.Network {
        if (self.address.len < 2) return null;
        const family = self.address[1];
        const begin: usize = switch (family) {
            2 => 4,
            30 => 8,
            else => return null,
        };
        const length: usize = if (family == 2) 4 else 16;
        const mask_length_max: usize = if (family == 2) 16 else 28;
        if (self.address.len < begin + length or self.mask.len > mask_length_max)
            return error.InvalidLsdInterfaceSnapshot;
        const prefix = try prefix_bits(self.mask, begin, length);
        var address: Io.net.IpAddress = if (family == 2)
            .{ .ip4 = .{ .bytes = self.address[4..8].*, .port = 0 } }
        else
            .{ .ip6 = .{
                .bytes = self.address[8..24].*,
                .port = 0,
                .interface = .{ .index = index },
            } };
        if (address == .ip6) {
            if (self.address.len >= 28 and read_u32(self.address, 24) != 0 and
                read_u32(self.address, 24) != index) return error.InvalidLsdInterfaceSnapshot;
            if (link_local(address.ip6.bytes)) {
                const embedded = std.mem.readInt(u16, address.ip6.bytes[2..4], .big);
                if (embedded != 0 and embedded != index)
                    return error.InvalidLsdInterfaceSnapshot;
                @memset(address.ip6.bytes[2..4], 0);
            }
        }
        const result: policy.Network = .{ .address = address, .prefix_bits = prefix };
        try result.validate();
        return result;
    }
};

const Selection = struct {
    networks: [policy.interfaces_max]policy.Network = undefined,
    indices: [policy.interfaces_max]u16 = undefined,
    len: usize = 0,

    fn add(self: *Selection, index: u16, network: policy.Network) !void {
        for (self.networks[0..self.len], self.indices[0..self.len]) |*previous, previous_index| {
            const same_family = std.meta.activeTag(previous.address) ==
                std.meta.activeTag(network.address);
            if (previous_index != index or !same_family) continue;
            if (network.address == .ip6 and link_local(network.address.ip6.bytes) and
                !link_local(previous.address.ip6.bytes)) previous.* = network;
            return;
        }
        if (self.len == self.networks.len) return error.TooManyLsdInterfaces;
        self.networks[self.len] = network;
        self.indices[self.len] = index;
        self.len += 1;
    }
};

pub fn discover(io: Io, buffer: []u8, output: []policy.Network) ![]policy.Network {
    try io.checkCancel();
    if (overlaps(buffer, output)) return error.OverlappingBuffers;
    if (comptime builtin.os.tag == .macos) {
        if (buffer.len < bytes_max) return error.BufferTooSmall;
        const mib: [6]c_int = .{ 4, 17, 0, 0, 3, 0 };
        var length: usize = bytes_max;
        const rc = std.c.sysctl(&mib, mib.len, buffer.ptr, &length, null, 0);
        switch (std.posix.errno(rc)) {
            .SUCCESS => {},
            .NOMEM => return error.LsdInterfaceEnumerationTooLarge,
            .ACCES, .PERM => return error.AccessDenied,
            else => return error.SystemResources,
        }
        if (length > bytes_max) return error.LsdInterfaceEnumerationTooLarge;
        try io.checkCancel();
        return parse_darwin(buffer[0..length], output);
    }
    if (comptime builtin.os.tag == .linux) {
        if (buffer.len < bytes_max) return error.BufferTooSmall;
        var found: [netlink.addresses_max]netlink.Address = undefined;
        const addresses = netlink.discover(io, buffer, &found) catch |err| switch (err) {
            error.NetlinkDumpTooLarge => return error.LsdInterfaceEnumerationTooLarge,
            error.InvalidNetlinkMessage => return error.InvalidLsdInterfaceSnapshot,
            error.TooManyInterfaces => return error.TooManyLsdInterfaces,
            else => |other| return other,
        };
        return select_netlink(addresses, output);
    }
    if (comptime builtin.os.tag == .windows) return discover_windows(io, buffer, output);
    return error.LsdInterfaceEnumerationUnsupported;
}

fn discover_windows(io: Io, buffer: []u8, output: []policy.Network) ![]policy.Network {
    if (buffer.len < bytes_max) return error.BufferTooSmall;
    const begin = std.mem.alignForward(usize, @intFromPtr(buffer.ptr), @alignOf(iphlpapi.Adapter));
    const offset = begin - @intFromPtr(buffer.ptr);
    const aligned = buffer[offset..][0..@min(buffer.len - offset, bytes_max)];
    var size: u32 = @intCast(aligned.len);
    const first: *iphlpapi.Adapter = @ptrCast(@alignCast(aligned.ptr));
    const flags = iphlpapi.adapter_flags_skip_extras;
    const family: u32 = iphlpapi.family_unspecified;
    switch (iphlpapi.api.GetAdaptersAddresses(family, flags, null, first, &size)) {
        iphlpapi.status_success => {},
        iphlpapi.status_no_data => return output[0..0],
        iphlpapi.status_buffer_overflow => return error.LsdInterfaceEnumerationTooLarge,
        iphlpapi.status_access_denied => return error.AccessDenied,
        else => return error.SystemResources,
    }
    try io.checkCancel();
    return parse_windows(aligned, output);
}

pub fn parse_windows(bytes: []const u8, output: []policy.Network) ![]policy.Network {
    if (bytes.len > bytes_max) return error.LsdInterfaceEnumerationTooLarge;
    if (overlaps(bytes, output)) return error.OverlappingBuffers;
    var selection: Selection = .{};
    var adapter = try windows_view(iphlpapi.Adapter, bytes, @intFromPtr(bytes.ptr));
    var adapters_len: usize = 0;
    while (adapter) |current| {
        if (adapters_len == links_max) return error.TooManyLsdInterfaces;
        adapters_len += 1;
        if (current.length < @sizeOf(iphlpapi.Adapter)) return error.InvalidLsdInterfaceSnapshot;
        if (windows_eligible(current)) try windows_adapter(bytes, current, &selection);
        adapter = try windows_view(iphlpapi.Adapter, bytes, windows_address(current.next));
    }
    if (selection.len > output.len) return error.BufferTooSmall;
    @memcpy(output[0..selection.len], selection.networks[0..selection.len]);
    return output[0..selection.len];
}

fn windows_eligible(adapter: *const iphlpapi.Adapter) bool {
    if (adapter.operational_status != windows_status_up) return false;
    if (adapter.flags & windows_flag_no_multicast != 0) return false;
    return switch (adapter.interface_type) {
        windows_type_ppp, windows_type_loopback, windows_type_tunnel => false,
        else => true,
    };
}

fn windows_adapter(
    bytes: []const u8,
    adapter: *const iphlpapi.Adapter,
    selection: *Selection,
) !void {
    const first = windows_address(adapter.first_unicast);
    var unicast = try windows_view(iphlpapi.UnicastAddress, bytes, first);
    var unicast_len: usize = 0;
    while (unicast) |current| {
        if (unicast_len == windows_addresses_max) return error.TooManyLsdInterfaces;
        unicast_len += 1;
        if (current.length < @sizeOf(iphlpapi.UnicastAddress))
            return error.InvalidLsdInterfaceSnapshot;
        if (try windows_network(bytes, adapter, current)) |found|
            try selection.add(found.index, found.network);
        unicast = try windows_view(iphlpapi.UnicastAddress, bytes, windows_address(current.next));
    }
}

const WindowsNetwork = struct { index: u16, network: policy.Network };

fn windows_network(
    bytes: []const u8,
    adapter: *const iphlpapi.Adapter,
    unicast: *const iphlpapi.UnicastAddress,
) !?WindowsNetwork {
    const pointer = unicast.address.sockaddr orelse return error.InvalidLsdInterfaceSnapshot;
    if (unicast.address.sockaddr_len < 2) return error.InvalidLsdInterfaceSnapshot;
    const sockaddr_len: usize = @intCast(unicast.address.sockaddr_len);
    const sockaddr = try windows_span(bytes, @intFromPtr(pointer), sockaddr_len);
    if (unicast.dad_state != windows_dad_preferred) return null;
    const family = read_u16(sockaddr, 0);
    const is_ip4 = family == iphlpapi.family_ip4;
    if (!is_ip4 and family != iphlpapi.family_ip6) return null;
    const length_min: usize = if (is_ip4) 16 else 28;
    if (sockaddr.len < length_min) return error.InvalidLsdInterfaceSnapshot;
    const bits_max: u8 = if (is_ip4) 32 else 128;
    if (unicast.on_link_prefix_length > bits_max) return error.InvalidLsdInterfaceSnapshot;
    const index_wide = if (is_ip4) adapter.interface_index else adapter.ipv6_interface_index;
    if (index_wide == 0 or index_wide > std.math.maxInt(u16)) return null;
    const index: u16 = @intCast(index_wide);
    const address: Io.net.IpAddress = if (is_ip4)
        .{ .ip4 = .{ .bytes = sockaddr[4..8].*, .port = 0 } }
    else
        .{ .ip6 = .{ .bytes = sockaddr[8..24].*, .port = 0, .interface = .{ .index = index } } };
    const network: policy.Network = .{
        .address = address,
        .prefix_bits = unicast.on_link_prefix_length,
    };
    network.validate() catch return null;
    return .{ .index = index, .network = network };
}

fn windows_address(pointer: anytype) usize {
    return if (pointer) |value| @intFromPtr(value) else 0;
}

fn windows_view(comptime T: type, bytes: []const u8, address: usize) !?*const T {
    if (address == 0) return null;
    if (address % @alignOf(T) != 0) return error.InvalidLsdInterfaceSnapshot;
    _ = try windows_span(bytes, address, @sizeOf(T));
    return @ptrFromInt(address);
}

fn windows_span(bytes: []const u8, address: usize, length: usize) ![]const u8 {
    const begin = @intFromPtr(bytes.ptr);
    if (address < begin or address - begin > bytes.len) return error.InvalidLsdInterfaceSnapshot;
    const offset = address - begin;
    if (length > bytes.len - offset) return error.InvalidLsdInterfaceSnapshot;
    return bytes[offset..][0..length];
}

pub fn select_netlink(
    addresses: []const netlink.Address,
    output: []policy.Network,
) ![]policy.Network {
    var selection: Selection = .{};
    for (addresses) |entry| {
        if (entry.index == 0 or entry.index > std.math.maxInt(u16)) continue;
        const network: policy.Network = .{
            .address = entry.address,
            .prefix_bits = entry.prefix_bits,
        };
        network.validate() catch continue;
        try selection.add(@intCast(entry.index), network);
    }
    if (selection.len > output.len) return error.BufferTooSmall;
    @memcpy(output[0..selection.len], selection.networks[0..selection.len]);
    return output[0..selection.len];
}

pub fn parse_darwin(bytes: []const u8, output: []policy.Network) ![]policy.Network {
    if (bytes.len > bytes_max) return error.LsdInterfaceEnumerationTooLarge;
    if (overlaps(bytes, output)) return error.OverlappingBuffers;
    var links: Links = .{};
    var cursor: Cursor = .{ .bytes = bytes };
    while (try cursor.next()) |message| if (message[3] == 14) try links.add(message);
    cursor.offset = 0;
    var selection: Selection = .{};
    while (try cursor.next()) |message| {
        if (message[3] != 12) continue;
        if (message.len < 20) return error.InvalidLsdInterfaceSnapshot;
        const index = read_u16(message, 12);
        if (!links.eligible(index)) continue;
        const addresses = try Addresses.decode(message);
        if (try addresses.network(index)) |network| try selection.add(index, network);
    }
    if (selection.len > output.len) return error.BufferTooSmall;
    @memcpy(output[0..selection.len], selection.networks[0..selection.len]);
    return output[0..selection.len];
}

fn prefix_bits(mask: []const u8, begin: usize, length: usize) !u8 {
    var prefix: u8 = 0;
    var ended = false;
    for (0..length) |index| {
        const byte = if (begin + index < mask.len) mask[begin + index] else @as(u8, 0);
        for (0..8) |bit| {
            const present = byte & (@as(u8, 0x80) >> @intCast(bit)) != 0;
            if (ended and present) return error.InvalidLsdInterfaceSnapshot;
            if (present) prefix += 1 else ended = true;
        }
    }
    if (prefix == 0) return error.InvalidLsdNetwork;
    return prefix;
}

fn overlaps(bytes: []const u8, output: []policy.Network) bool {
    const output_bytes = std.mem.sliceAsBytes(output);
    return bytes.len != 0 and output_bytes.len != 0 and
        @intFromPtr(bytes.ptr) < @intFromPtr(output_bytes.ptr) + output_bytes.len and
        @intFromPtr(output_bytes.ptr) < @intFromPtr(bytes.ptr) + bytes.len;
}

fn link_local(bytes: [16]u8) bool {
    return bytes[0] == 0xfe and bytes[1] & 0xc0 == 0x80;
}

fn read_u16(bytes: []const u8, offset: usize) u16 {
    return std.mem.readInt(u16, bytes[offset..][0..2], .little);
}

fn read_u32(bytes: []const u8, offset: usize) u32 {
    return std.mem.readInt(u32, bytes[offset..][0..4], .little);
}

fn test_link(bytes: []u8, index: u16, flags: u32) void {
    @memset(bytes[0..16], 0);
    std.mem.writeInt(u16, bytes[0..2], 16, .little);
    bytes[2] = 5;
    bytes[3] = 14;
    std.mem.writeInt(u32, bytes[8..12], flags, .little);
    std.mem.writeInt(u16, bytes[12..14], index, .little);
}

fn test_address(bytes: []u8, index: u16, family: Family) usize {
    const size: usize = if (family == .ip4) 44 else 76;
    @memset(bytes[0..size], 0);
    std.mem.writeInt(u16, bytes[0..2], @intCast(size), .little);
    bytes[2] = 5;
    bytes[3] = 12;
    std.mem.writeInt(u32, bytes[4..8], 0x24, .little);
    std.mem.writeInt(u16, bytes[12..14], index, .little);
    if (family == .ip4) {
        bytes[20] = 7;
        bytes[21] = 2;
        @memset(bytes[24..27], 255);
        bytes[28] = 16;
        bytes[29] = 2;
        @memcpy(bytes[32..36], &[_]u8{ 192, 168, 1, 2 });
    } else {
        bytes[20] = 28;
        bytes[21] = 30;
        @memset(bytes[28..36], 255);
        bytes[48] = 28;
        bytes[49] = 30;
        bytes[56] = 0xfe;
        bytes[57] = 0x80;
        std.mem.writeInt(u16, bytes[58..60], index, .big);
        bytes[71] = 1;
    }
    return size;
}

const Family = enum { ip4, ip6 };

test "LSD interfaces: route messages select only active multicast non-point-to-point links" {
    var bytes: [360]u8 = undefined;
    var end: usize = 0;
    for ([_]u32{ 0x8001, 0x8009, 0x8011, 0x8000, 1 }, 1..) |flags, index| {
        test_link(bytes[end..], @intCast(index), flags);
        end += 16;
        end += test_address(bytes[end..], @intCast(index), .ip4);
    }
    var output: [16]policy.Network = undefined;
    const networks = try parse_darwin(bytes[0..end], &output);
    try std.testing.expectEqual(@as(usize, 1), networks.len);
    try std.testing.expectEqual(@as(u8, 24), networks[0].prefix_bits);
    try std.testing.expectEqualSlices(u8, &.{ 192, 168, 1, 2 }, &networks[0].address.ip4.bytes);
}

test "LSD interfaces: IPv6 link scope is normalized and preferred over global aliases" {
    var bytes: [244]u8 = undefined;
    test_link(&bytes, 11, 0x8001);
    var end: usize = 16;
    end += test_address(bytes[end..], 11, .ip6);
    @memcpy(bytes[72..88], &[_]u8{ 0x20, 1, 0xd, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1 });
    end += test_address(bytes[end..], 11, .ip6);
    end += test_address(bytes[end..], 11, .ip6);
    var output: [16]policy.Network = undefined;
    const networks = try parse_darwin(bytes[0..end], &output);
    try std.testing.expectEqual(@as(usize, 1), networks.len);
    try std.testing.expectEqual(@as(u8, 64), networks[0].prefix_bits);
    try std.testing.expectEqual(@as(u32, 11), networks[0].address.ip6.interface.index);
    try std.testing.expectEqualSlices(
        u8,
        &.{ 0xfe, 0x80, 0, 0 },
        networks[0].address.ip6.bytes[0..4],
    );
    bytes[16 + 76 + 58] = 1;
    try std.testing.expectError(
        error.InvalidLsdInterfaceSnapshot,
        parse_darwin(bytes[0..end], &output),
    );
}

test "LSD interfaces: malformed snapshots and capacity fail without output mutation" {
    var bytes: [60]u8 = undefined;
    test_link(&bytes, 2, 0x8001);
    _ = test_address(bytes[16..], 2, .ip4);
    var output: [1]policy.Network = .{.{ .address = .{ .ip4 = .loopback(0) }, .prefix_bits = 8 }};
    for (1..bytes.len) |length| {
        if (length == 16) continue;
        try std.testing.expectError(
            error.InvalidLsdInterfaceSnapshot,
            parse_darwin(bytes[0..length], &output),
        );
        try std.testing.expectEqual(@as(u8, 8), output[0].prefix_bits);
    }
    try std.testing.expectError(error.BufferTooSmall, parse_darwin(&bytes, &.{}));
    bytes[16 + 20 + 5] = 0x7f;
    try std.testing.expectError(error.InvalidLsdInterfaceSnapshot, parse_darwin(&bytes, &output));
    try std.testing.expectEqual(@as(u8, 8), output[0].prefix_bits);
    var oversized: [bytes_max + 1]u8 = undefined;
    try std.testing.expectError(
        error.LsdInterfaceEnumerationTooLarge,
        parse_darwin(&oversized, &output),
    );
}

test "LSD interfaces: real startup query uses caller storage without joining multicast" {
    if (builtin.os.tag != .macos) return error.SkipZigTest;
    var bytes: [bytes_max]u8 = undefined;
    var output: [policy.interfaces_max]policy.Network = undefined;
    const networks = try discover(testing_io, &bytes, &output);
    for (networks) |network| {
        try network.validate();
        try std.testing.expectEqual(@as(u16, 0), network.address.getPort());
        if (network.address == .ip4) try std.testing.expect(network.address.ip4.bytes[0] != 127);
    }
}

test "LSD interfaces: fixed link and selection bounds reject excess and overlap atomically" {
    var links: [129 * 16]u8 = undefined;
    for (0..129) |index| test_link(links[index * 16 ..], @intCast(index + 1), 0x8001);
    var output: [16]policy.Network = undefined;
    try std.testing.expectError(error.TooManyLsdInterfaces, parse_darwin(&links, &output));
    var bytes: [17 * 60]u8 align(@alignOf(policy.Network)) = undefined;
    for (0..17) |index| {
        test_link(bytes[index * 60 ..], @intCast(index + 1), 0x8001);
        _ = test_address(bytes[index * 60 + 16 ..], @intCast(index + 1), .ip4);
    }
    output[0] = .{ .address = .{ .ip4 = .loopback(0) }, .prefix_bits = 8 };
    try std.testing.expectError(error.TooManyLsdInterfaces, parse_darwin(&bytes, &output));
    try std.testing.expectEqual(@as(u8, 8), output[0].prefix_bits);
    const aliased: *policy.Network = @ptrCast(&bytes);
    try std.testing.expectError(
        error.OverlappingBuffers,
        parse_darwin(&bytes, @as(*[1]policy.Network, @ptrCast(aliased))),
    );
}

const WindowsFixture = extern struct {
    adapters: [3]iphlpapi.Adapter,
    unicasts: [4]iphlpapi.UnicastAddress,
    sockaddrs: [4]iphlpapi.Sockaddr,
};

fn windows_test_adapter(fixture: *WindowsFixture, slot: usize, index: u32, kind: u32) void {
    const adapter = &fixture.adapters[slot];
    adapter.length = @sizeOf(iphlpapi.Adapter);
    adapter.interface_index = index;
    adapter.ipv6_interface_index = index;
    adapter.operational_status = windows_status_up;
    adapter.interface_type = kind;
    if (slot + 1 < fixture.adapters.len) adapter.next = &fixture.adapters[slot + 1];
}

fn windows_test_unicast(fixture: *WindowsFixture, slot: usize, prefix: u8) void {
    const unicast = &fixture.unicasts[slot];
    unicast.length = @sizeOf(iphlpapi.UnicastAddress);
    unicast.dad_state = windows_dad_preferred;
    unicast.on_link_prefix_length = prefix;
    const sockaddr = &fixture.sockaddrs[slot];
    const is_ip4 = sockaddr.family == iphlpapi.family_ip4;
    unicast.address = .{ .sockaddr = sockaddr, .sockaddr_len = if (is_ip4) 16 else 28 };
}

fn windows_test_fixture(fixture: *WindowsFixture) void {
    fixture.* = std.mem.zeroes(WindowsFixture);
    windows_test_adapter(fixture, 0, 4, 6);
    windows_test_adapter(fixture, 1, 1, windows_type_loopback);
    windows_test_adapter(fixture, 2, 9, 71);
    const link: [16]u8 = .{ 0xfe, 0x80, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1 };
    var global = link;
    global[0] = 0x20;
    global[1] = 0x01;
    fixture.sockaddrs[0] = .{ .family = iphlpapi.family_ip4, .ip4_bytes = .{ 192, 168, 1, 20 } };
    fixture.sockaddrs[1] = .{ .family = iphlpapi.family_ip6, .ip6_bytes = global };
    fixture.sockaddrs[2] = .{ .family = iphlpapi.family_ip6, .ip6_bytes = link };
    fixture.sockaddrs[3] = .{ .family = iphlpapi.family_ip4, .ip4_bytes = .{ 127, 0, 0, 1 } };
    for (0..4) |slot| windows_test_unicast(fixture, slot, if (slot == 0) 24 else 64);
    fixture.unicasts[3].on_link_prefix_length = 8;
    fixture.unicasts[0].next = &fixture.unicasts[1];
    fixture.unicasts[1].next = &fixture.unicasts[2];
    fixture.adapters[0].first_unicast = &fixture.unicasts[0];
    fixture.adapters[1].first_unicast = &fixture.unicasts[3];
}

fn windows_count(fixture: *const WindowsFixture) !usize {
    var output: [4]policy.Network = undefined;
    return (try parse_windows(std.mem.asBytes(fixture), &output)).len;
}

test "LSD interfaces: windows adapters select active multicast links per family" {
    var fixture: WindowsFixture = undefined;
    windows_test_fixture(&fixture);
    var output: [4]policy.Network = undefined;
    const networks = try parse_windows(std.mem.asBytes(&fixture), &output);
    try std.testing.expectEqual(@as(usize, 2), networks.len);
    try std.testing.expectEqualSlices(u8, &.{ 192, 168, 1, 20 }, &networks[0].address.ip4.bytes);
    try std.testing.expectEqual(@as(u8, 24), networks[0].prefix_bits);
    try std.testing.expect(link_local(networks[1].address.ip6.bytes));
    try std.testing.expectEqual(@as(u32, 4), networks[1].address.ip6.interface.index);
    try std.testing.expectError(
        error.BufferTooSmall,
        parse_windows(std.mem.asBytes(&fixture), output[0..1]),
    );
    fixture.unicasts[0].dad_state = 1;
    fixture.adapters[0].flags = windows_flag_no_multicast;
    try std.testing.expectEqual(@as(usize, 0), try windows_count(&fixture));
    fixture.adapters[0].flags = 0;
    fixture.adapters[0].operational_status = 2;
    try std.testing.expectEqual(@as(usize, 0), try windows_count(&fixture));
    fixture.adapters[0].operational_status = windows_status_up;
    fixture.adapters[0].interface_type = windows_type_tunnel;
    try std.testing.expectEqual(@as(usize, 0), try windows_count(&fixture));
    fixture.adapters[0].interface_type = 6;
    const remaining = try parse_windows(std.mem.asBytes(&fixture), &output);
    try std.testing.expectEqual(@as(usize, 1), remaining.len);
    try std.testing.expect(remaining[0].address == .ip6);
}

fn windows_expect_invalid(fixture: *WindowsFixture, expected: anyerror) !void {
    var output: [1]policy.Network = .{.{ .address = .{ .ip4 = .loopback(0) }, .prefix_bits = 8 }};
    try std.testing.expectError(expected, parse_windows(std.mem.asBytes(fixture), &output));
    try std.testing.expectEqual(@as(u8, 8), output[0].prefix_bits);
    windows_test_fixture(fixture);
}

test "LSD interfaces: windows malformed adapter snapshots fail explicitly without output" {
    const invalid = error.InvalidLsdInterfaceSnapshot;
    var fixture: WindowsFixture = undefined;
    var outside: iphlpapi.UnicastAddress = std.mem.zeroes(iphlpapi.UnicastAddress);
    windows_test_fixture(&fixture);
    fixture.unicasts[1].next = &outside;
    try windows_expect_invalid(&fixture, invalid);
    const end = @intFromPtr(&fixture) + @sizeOf(WindowsFixture);
    const next_bytes = std.mem.asBytes(&fixture.unicasts[1].next);
    std.mem.writeInt(usize, next_bytes[0..@sizeOf(usize)], end - 8, .native);
    try windows_expect_invalid(&fixture, invalid);
    const misaligned = @intFromPtr(&fixture.unicasts[2]) + 4;
    std.mem.writeInt(usize, next_bytes[0..@sizeOf(usize)], misaligned, .native);
    try windows_expect_invalid(&fixture, invalid);
    fixture.unicasts[0].address.sockaddr_len = 8;
    try windows_expect_invalid(&fixture, invalid);
    fixture.unicasts[0].address.sockaddr = null;
    try windows_expect_invalid(&fixture, invalid);
    fixture.unicasts[0].on_link_prefix_length = 33;
    try windows_expect_invalid(&fixture, invalid);
    fixture.adapters[2].length = 8;
    try windows_expect_invalid(&fixture, invalid);
    fixture.unicasts[2].next = &fixture.unicasts[0];
    try windows_expect_invalid(&fixture, error.TooManyLsdInterfaces);
    fixture.adapters[2].next = &fixture.adapters[0];
    try windows_expect_invalid(&fixture, error.TooManyLsdInterfaces);
    const bytes = std.mem.asBytes(&fixture);
    var output: [4]policy.Network = undefined;
    try std.testing.expectError(invalid, parse_windows(bytes[0..16], &output));
    try std.testing.expectError(invalid, parse_windows(bytes[1..], &output));
}

test "LSD interfaces: real windows adapter query uses caller storage" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    var bytes: [bytes_max]u8 = undefined;
    var output: [policy.interfaces_max]policy.Network = undefined;
    const networks = try discover(testing_io, &bytes, &output);
    for (networks) |network| try network.validate();
}

fn netlink_ip4(bytes: [4]u8, prefix: u8) netlink.Address {
    const address: Io.net.IpAddress = .{ .ip4 = .{ .bytes = bytes, .port = 0 } };
    return .{ .index = 2, .address = address, .prefix_bits = prefix };
}

fn netlink_ip6(bytes: [16]u8) netlink.Address {
    const address: Io.net.Ip6Address = .{
        .bytes = bytes,
        .port = 0,
        .interface = .{ .index = 2 },
    };
    return .{ .index = 2, .address = .{ .ip6 = address }, .prefix_bits = 64 };
}

test "LSD interfaces: linux netlink addresses select one network per family and interface" {
    const scoped: [16]u8 = .{ 0xfe, 0x80, 0, 0, 0, 0, 0, 0, 1, 2, 3, 4, 5, 6, 7, 8 };
    var global = scoped;
    global[0] = 0x20;
    global[1] = 0x01;
    const addresses = [_]netlink.Address{
        netlink_ip4(.{ 192, 168, 7, 2 }, 24),
        netlink_ip4(.{ 192, 168, 8, 2 }, 24),
        netlink_ip6(global),
        netlink_ip6(scoped),
        netlink_ip4(.{ 10, 0, 0, 2 }, 0),
    };
    var output: [4]policy.Network = undefined;
    const networks = try select_netlink(&addresses, &output);
    try std.testing.expectEqual(@as(usize, 2), networks.len);
    try std.testing.expectEqualSlices(u8, &.{ 192, 168, 7, 2 }, &networks[0].address.ip4.bytes);
    try std.testing.expect(link_local(networks[1].address.ip6.bytes));
    try std.testing.expectError(error.BufferTooSmall, select_netlink(&addresses, output[0..1]));
}

test {
    _ = netlink;
}
